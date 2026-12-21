#if canImport(Darwin) || canImport(Glibc)

/// IPv4 の範囲（ネットワークアドレスとプレフィックス長）。表示は `192.0.2.0/24`
public struct IPv4Subnet: Hashable, Sendable, CustomStringConvertible {
    public let network: IPv4Host
    public let prefixLength: Int

    /// `address` を含む、長さ `prefixLength`（0–32 に丸める）の範囲
    public init(containing address: IPv4Host, prefixLength: Int) {
        let length = min(max(prefixLength, 0), 32)
        self.prefixLength = length
        network = IPv4Host(numericValue: address.numericValue & Self.mask(length))
    }

    /// `netmask` のプレフィックス長。1 のビットが上から続いていなければ nil
    public static func prefixLength(of netmask: IPv4Host) -> Int? {
        let value = netmask.numericValue
        let length = (~value).leadingZeroBitCount
        return mask(length) == value ? length : nil
    }

    public var netmask: IPv4Host { IPv4Host(numericValue: Self.mask(prefixLength)) }

    /// 範囲の最後のアドレス（/31 と /32 を除けば、ブロードキャストアドレス）
    public var broadcast: IPv4Host { IPv4Host(numericValue: network.numericValue | ~Self.mask(prefixLength)) }

    public func contains(_ host: IPv4Host) -> Bool {
        host.numericValue & Self.mask(prefixLength) == network.numericValue
    }

    public var description: String { "\(network)/\(prefixLength)" }

    static func mask(_ length: Int) -> UInt32 {
        length <= 0 ? 0 : UInt32.max << UInt32(32 - min(length, 32))
    }
}

/// エアリーを探すときにユニキャストで聞いて回る相手（CLAUDE.md「発見」）
///
/// マルチキャストとブロードキャストを iPhone のアプリから送るには、申請して認められる entitlement が要る。
/// そこで、この端末がいま入っている Wi-Fi のサブネットのアドレスに、1つずつユニキャストで聞く（`../../bravia/app` の BD Bridge と同じ考え方）。
/// 決まり:
/// - 聞くのは、家の LAN でありうるインターフェース（`IPv4Interface.isLAN`）だけ。携帯（`pdp_ip`）と VPN（`utun`、`ipsec`）の範囲は、
///   そのトンネル自身のもので、家の LAN ではない
/// - サブネットが /24 より広くても、この端末のアドレスを含む /24 だけを聞く（/16 を全部聞くと 6 万件を超える）。
///   それより狭ければ、そのサブネットをそのまま聞く。広い範囲を使う家では、エアリーの IP を手で入れる
/// - サブネットのネットワークアドレスとブロードキャストアドレス、この端末自身のアドレス（どのインターフェースのものも）は聞かない。
///   /24 に絞ったときも、落とすのは本当のサブネットのネットワークアドレスとブロードキャストアドレスだけで、
///   /24 の端（`x.y.z.0` と `x.y.z.255`）は、広いサブネットの中では普通のホストなので聞く
/// - /31 と /32 には、聞く相手がいないものとする（BD Bridge と同じ）
/// - 同じサブネットに2つのインターフェースがあっても（Mac の Wi-Fi と有線など）、同じアドレスには1回だけ聞く
public enum LocalNetwork {
    /// 聞いて回る範囲の最も広いプレフィックス長
    public static let widestSweptPrefixLength = 24

    /// 聞いて回る範囲と相手
    public struct Sweep: Sendable, Equatable {
        /// 聞いて回る範囲。インターフェースの順で、同じ範囲は1つにまとめる（画面に「192.0.2.0/24 を探しています」と出すため）
        public var subnets: [IPv4Subnet]
        /// 聞く相手。範囲ごとにアドレスの順
        public var hosts: [IPv4Host]

        public init(subnets: [IPv4Subnet] = [], hosts: [IPv4Host] = []) {
            self.subnets = subnets
            self.hosts = hosts
        }

        public var isEmpty: Bool { hosts.isEmpty }
    }

    /// この端末の、家の LAN でありうるインターフェース（`IPv4Interface.isLAN`）
    public static func lanInterfaces() -> [IPv4Interface] {
        NetworkInterface.ipv4Interfaces().filter(\.isLAN)
    }

    /// `interfaces` から、聞いて回る範囲と相手を決める（決まりは型の説明）。LAN でないインターフェースは無視する
    public static func sweep(_ interfaces: [IPv4Interface]) -> Sweep {
        sweep(interfaces) { _ in true }
    }

    /// 以前 `host` にいた機器を探し直すときの範囲と相手: `host` を含むサブネットにいるインターフェースの分だけ
    ///
    /// DHCP は、アドレスをそのサブネットの中で配り直すので、動いたならそこにいる。
    /// この端末が `host` を含まないサブネット（外出先の Wi-Fi など）にいれば空で、そこは聞いて回らない。
    /// ただし、よその LAN がたまたま同じサブネット（ルーターの既定のままの、よくある範囲）なら見分けられず、
    /// そこを聞いて回る（SSID もゲートウェイの MAC アドレスも、アプリからは読めない）。
    /// サブネットが /24 より広ければ、聞くのはこの端末のまわりの /24 だけなので、`host` がそこに入っていないこともある
    public static func sweep(near host: IPv4Host, on interfaces: [IPv4Interface]) -> Sweep {
        sweep(interfaces) { subnet in subnet.contains(host) }
    }

    /// いまいるネットワークを表す文字列。Wi-Fi を替える、Wi-Fi が切れる、この端末のアドレスが変わる、で変わり、じっとしていれば変わらない。
    /// 探し直しを「ネットワークが変わるまで1回」にするときの目印に使う
    ///
    /// 入れるのは、聞いて回るのに使うインターフェース（`IPv4Interface.isLAN`）だけ。探し直しで聞く相手は、これだけで決まる。
    /// 携帯（`pdp_ip`）のアドレスは、家の Wi-Fi にいても事業者の都合でいつでも変わり（BD Bridge で起きた）、
    /// VPN（`utun`、`ipsec`）はつなぎ直すたびに変わる。どちらも入れると、聞く相手は同じなのに、そのたびに探し直すことになる
    public static func signature(of interfaces: [IPv4Interface]) -> String {
        interfaces.filter(\.isLAN)
            .map { "\($0.name)=\($0.address)/\($0.netmask.map { "\($0)" } ?? "?")" }
            .sorted()
            .joined(separator: ",")
    }

    /// ローカルネットワークの許可を確かめるときに、接続を向ける相手（`interface` のサブネットの、この端末ではない誰か）:
    /// サブネットの最初のアドレス（ふつうはルーター）、それがこの端末なら2番目。そこに誰かいるかは問わない（BD Bridge と同じ）。
    /// LAN でないインターフェース、/31 と /32 には無い
    public static func neighbour(on interface: IPv4Interface) -> IPv4Host? {
        guard interface.isLAN, let netmask = interface.netmask, let length = IPv4Subnet.prefixLength(of: netmask), length <= 30 else {
            return nil
        }
        let subnet = IPv4Subnet(containing: interface.address, prefixLength: length)
        return [subnet.network.numericValue &+ 1, subnet.network.numericValue &+ 2]
            .map(IPv4Host.init(numericValue:))
            .first { $0 != interface.address && $0 != subnet.broadcast }
    }

    // MARK: - 下請け

    private static func sweep(_ interfaces: [IPv4Interface], where accepts: (IPv4Subnet) -> Bool) -> Sweep {
        let own = Set(interfaces.map(\.address))
        var result = Sweep()
        var asked = Set<IPv4Host>()
        for interface in interfaces where interface.isLAN {
            guard let netmask = interface.netmask, let length = IPv4Subnet.prefixLength(of: netmask), length <= 30 else { continue }
            let subnet = IPv4Subnet(containing: interface.address, prefixLength: length)
            guard accepts(subnet) else { continue }
            let swept = IPv4Subnet(containing: interface.address, prefixLength: max(length, widestSweptPrefixLength))
            let hosts = (swept.network.numericValue...swept.broadcast.numericValue)
                .map(IPv4Host.init(numericValue:))
                .filter { $0 != subnet.network && $0 != subnet.broadcast && !own.contains($0) && !asked.contains($0) }
            guard !hosts.isEmpty else { continue }
            if !result.subnets.contains(swept) {
                result.subnets.append(swept)
            }
            asked.formUnion(hosts)
            result.hosts += hosts
        }
        return result
    }
}

extension IPv4Interface {
    /// エアリーがこの端末と並んでいうる、家の LAN のインターフェースか: Wi-Fi か有線（Mac）
    ///
    /// 動いていて、ブロードキャストができ（`IFF_BROADCAST`）、ループバックでもポイントツーポイントでもないもの。
    /// 携帯（`pdp_ip`）と VPN（`utun`、`ipsec`）は、フラグが何であっても名前で除く（BD Bridge で、フラグの立ったトンネルを見た）。
    /// リンクローカル（169.254.0.0/16、DHCP が来なかったときに自分で付けるアドレス）も除く。
    /// どのアドレスになるかは決まっていないので、この端末のまわりの /24 を聞いても、そこにいる見込みはほとんど無い
    public var isLAN: Bool {
        isUp && broadcast != nil && !isLoopback && !isPointToPoint
            && !Self.tunnelPrefixes.contains { name.hasPrefix($0) }
            && !Self.linkLocal.contains(address)
    }

    private static let tunnelPrefixes = ["pdp_ip", "utun", "ipsec"]
    private static let linkLocal = IPv4Subnet(containing: IPv4Host(numericValue: 0xA9FE_0000), prefixLength: 16)
}
#endif

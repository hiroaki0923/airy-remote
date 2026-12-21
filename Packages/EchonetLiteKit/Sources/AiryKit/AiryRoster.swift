/// 覚えている快適エアリー（公式アプリのゾーン）の一覧と、いま選んでいる1台
///
/// エアリーが2台ある家のためのもの。2台がネットワーク上でどう見えるかは確かめていない（別々の IP か、同じ IP の別のインスタンスか）。
/// どちらでも、1台は `AiryIdentity`（IP と EOJ と設定のキー）1つなので、ここでは区別しない。
/// 同じものかどうかは、設定のキー（`settingsKey`）で見る。IP が変わっても同じキーなら同じ1台
public struct AiryRoster: Sendable, Equatable {
    /// 覚えている順（見つかった順）
    public private(set) var units: [AiryIdentity]
    /// 選んでいる1台のキー。1台も覚えていなければ nil
    public private(set) var selectedKey: String?

    public init() {
        units = []
        selectedKey = nil
    }

    /// 保存してあったものから作る。`selected` が一覧に無ければ足し、あればそちらのアドレスを使う
    /// （選んでいる1台は、一覧とは別に保存している。一覧を持たない古い版が保存したものは、選んでいる1台だけ）
    public init(units: [AiryIdentity], selected: AiryIdentity?) {
        self.init()
        for unit in units {
            add(unit)
        }
        if let selected {
            add(selected)
            selectedKey = selected.settingsKey
        } else {
            selectedKey = self.units.first?.settingsKey
        }
    }

    public var selected: AiryIdentity? {
        units.first { $0.settingsKey == selectedKey }
    }

    /// 切り替える先があるか（2台以上を覚えているか）
    public var hasChoice: Bool { units.count > 1 }

    /// 一覧の何番目か（1 始まり）。名前を付けていないものを呼び分けるのに使う
    public func number(of key: String) -> Int? {
        units.firstIndex { $0.settingsKey == key }.map { $0 + 1 }
    }

    /// 見つけた中から1台を選んだ。それまでの一覧は捨てて、一緒に見つかったものを覚える（選んだものが `found` に無ければ、それだけを覚える）。
    ///
    /// 一覧は、アドレスとインスタンス番号の順に並べる。`found` は応答が届いた順のことがあり、そのままでは、
    /// 名前を付けていないものの番号（`number(of:)`）が探すたびに変わる。並べるのはここだけで、後からアドレスが変わっても順は変えない
    public mutating func choose(_ chosen: AiryIdentity, among found: [AiryIdentity]) {
        units = []
        if found.contains(where: { $0.settingsKey == chosen.settingsKey }) {
            for unit in found.sorted(by: AiryIdentity.byAddress) {
                add(unit)
            }
        }
        add(chosen)
        selectedKey = chosen.settingsKey
    }

    /// 覚えているものに切り替える。覚えていなければ何もせず nil
    @discardableResult
    public mutating func select(key: String) -> AiryIdentity? {
        guard let unit = units.first(where: { $0.settingsKey == key }) else { return nil }
        selectedKey = key
        return unit
    }

    /// 探して見えたものの中に、覚えているもの（同じキー）がいれば、アドレスと EOJ をそちらに合わせる。覚えていないものは足さない。
    /// 何か変わったら true
    @discardableResult
    public mutating func relocate(_ seen: [AiryIdentity]) -> Bool {
        var changed = false
        for unit in seen {
            guard let index = units.firstIndex(where: { $0.settingsKey == unit.settingsKey }), units[index] != unit else { continue }
            units[index] = unit
            changed = true
        }
        return changed
    }

    /// 全部忘れる
    public mutating func forgetAll() {
        units = []
        selectedKey = nil
    }

    /// 同じキーのものがあれば入れ替え（場所はそのまま）、無ければ末尾に足す
    private mutating func add(_ unit: AiryIdentity) {
        if let index = units.firstIndex(where: { $0.settingsKey == unit.settingsKey }) {
            units[index] = unit
        } else {
            units.append(unit)
        }
    }
}

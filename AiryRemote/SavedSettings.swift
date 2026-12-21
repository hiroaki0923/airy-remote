import AiryKit
import Foundation

/// 端末に保存するもの（UserDefaults）の読み書き。キーの名前は `DefaultsKey`、値の決まり（範囲に入っているかなど）は `AppModel` が見る
///
/// 起動引数（`-demo YES` など）も、同じ名前で UserDefaults から読める
struct SavedSettings {
    let defaults: UserDefaults

    /// 入力欄のアドレス。確かめる前のものも入る
    var address: String {
        get { defaults.string(forKey: DefaultsKey.address) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: DefaultsKey.address) }
    }

    /// デモを表示しているか
    var demo: Bool {
        get { defaults.bool(forKey: DefaultsKey.demo) }
        nonmutating set { defaults.set(newValue, forKey: DefaultsKey.demo) }
    }

    /// 設定温度の範囲。保存していなければ nil
    var setpointBounds: (lower: Int, upper: Int)? {
        get {
            guard let lower = defaults.object(forKey: DefaultsKey.setpointLower) as? Int,
                  let upper = defaults.object(forKey: DefaultsKey.setpointUpper) as? Int else { return nil }
            return (lower, upper)
        }
        nonmutating set {
            guard let newValue else { return }
            defaults.set(newValue.lower, forKey: DefaultsKey.setpointLower)
            defaults.set(newValue.upper, forKey: DefaultsKey.setpointUpper)
        }
    }

    /// 主電源を入れた後に系統を戻すか。保存していなければ戻す（ネットワークから入れると、止めてあった系統まで運転になるので。CLAUDE.md「主電源」）
    var restoresChannelsAfterPowerOn: Bool {
        get { defaults.object(forKey: DefaultsKey.restoresChannelsAfterPowerOn) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: DefaultsKey.restoresChannelsAfterPowerOn) }
    }

    /// 系統を戻すまでの待ち時間（秒）。保存していなければ nil
    var restoreDelaySeconds: Int? {
        get { defaults.object(forKey: DefaultsKey.restoreDelaySeconds) as? Int }
        nonmutating set {
            guard let newValue else { return }
            defaults.set(newValue, forKey: DefaultsKey.restoreDelaySeconds)
        }
    }

    /// エアリーの INF をマルチキャストで受けるか（feature flag。いまは起動引数だけ）
    var listensForAnnouncements: Bool {
        defaults.bool(forKey: DefaultsKey.listensForAnnouncements)
    }

    /// 覚えているエアリーの一覧と、選んでいる1台。
    ///
    /// 選んでいる1台は `identity`、一覧は `units` に置く。`identity` は、一覧を持たない版と同じキーで、同じ形（古い版に戻しても動く）。
    /// 一覧を持たない版が保存したものは、選んでいる1台だけの一覧として読む。選んでいる1台が無い（接続先を変えた後）なら、一覧も使わない
    var roster: AiryRoster {
        get {
            guard let selected = decoded(AiryIdentity.self, forKey: DefaultsKey.identity) else { return AiryRoster() }
            return AiryRoster(units: decoded([AiryIdentity].self, forKey: DefaultsKey.units) ?? [], selected: selected)
        }
        nonmutating set {
            store(newValue.selected, forKey: DefaultsKey.identity)
            store(newValue.units.isEmpty ? nil : newValue.units, forKey: DefaultsKey.units)
        }
    }

    /// エアリーに付けた名前。エアリーごと（`AiryIdentity.settingsKey`）に置く
    func names(for identity: AiryIdentity) -> UnitNames {
        decoded(UnitNames.self, forKey: DefaultsKey.names(identity.settingsKey)) ?? UnitNames()
    }

    func setNames(_ names: UnitNames, for identity: AiryIdentity) {
        guard let data = try? JSONEncoder().encode(names) else { return }
        defaults.set(data, forKey: DefaultsKey.names(identity.settingsKey))
    }

    private func decoded<Value: Decodable>(_ type: Value.Type, forKey key: String) -> Value? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    /// JSON にして置く。nil なら（JSON にできなくても）消す
    private func store<Value: Encodable>(_ value: Value?, forKey key: String) {
        if let value, let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

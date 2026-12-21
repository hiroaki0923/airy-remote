import Foundation

/// UserDefaults に置くものの名前を1か所にまとめる
///
/// 利用者の端末に残る名前なので、変えると保存してあった値を読めなくなる。
/// `demo` と「起動引数だけで使う」ものは、起動引数（`-demo YES`、`-openUnit YES` など）としても使い、シミュレータで画面を確かめるときに渡す。
enum DefaultsKey {
    // MARK: - 接続先

    /// 最後に入れたか見つけたエアリーの IPv4 アドレス（最初の画面の「詳しい設定」の入力欄）
    static let address = "address"
    /// いま選んでいるエアリー（`AiryIdentity` の JSON）。製造番号そのものは入っていない
    static let identity = "identity"
    /// 覚えているエアリーの一覧（`AiryIdentity` の配列の JSON）。エアリーが2台ある家で、切り替える先。選んでいる1台も入っている。
    /// 無ければ（一覧を持たない版が保存した）、`identity` の1台だけを覚えているものとして扱う（`AiryRoster`）
    static let units = "units"

    // MARK: - 設定

    /// 設定温度の範囲の下限と上限（℃）。無ければ 16–30℃
    static let setpointLower = "setpointLower"
    static let setpointUpper = "setpointUpper"

    /// 主電源を入れた後に、このアプリで切る前に停止していた系統を停止に戻すか。無ければ戻さない
    static let restoresChannelsAfterPowerOn = "restoresChannelsAfterPowerOn"
    /// 系統を戻すまでの待ち時間（秒）。無ければ 3 秒
    static let restoreDelaySeconds = "restoreDelaySeconds"

    /// ゾーン（エアリー1台）と系統の名前（`UnitNames` の JSON）。機器から取れないので、利用者が入れたものを端末に置く。
    /// キーは `AiryIdentity.settingsKey` で、IP が変わっても同じ機器なら同じ名前を引ける
    static func names(_ settingsKey: String) -> String { "names.\(settingsKey)" }

    // MARK: - 試しているもの（画面には出していない）

    /// 224.0.23.0 に join して、機器の状変アナウンス（INF）をマルチキャストで受けるか。無ければ受けない（`Announcements`）。
    /// 起動引数 `-listensForAnnouncements YES` でも渡せる。
    /// iPhone の実機では multicast entitlement が要るので、承認されるまではシミュレータでだけ使う
    static let listensForAnnouncements = "listensForAnnouncements"

    // MARK: - デモ

    /// デモ（偽のエアリー）を表示しているか。起動引数 `-demo YES` でデモから始められる
    static let demo = "demo"

    // MARK: - 起動引数だけで使う（シミュレータで画面を確かめるため）

    /// 起動したら全体のシート（主電源、運転モード、外気温、おでかけ）を開く（`-openUnit YES`）
    static let openUnit = "openUnit"
    /// 起動したら、全体のシートの中のおすすめタイマーの時間帯を開く（`-openTimer YES`）
    static let openTimer = "openTimer"
    /// 起動したら設定画面を開く（`-openSettings YES`）
    static let openSettings = "openSettings"
    /// 起動したら設定画面の「診断情報」まで開き、診断情報を作る（`-openDiagnostics YES`）
    static let openDiagnostics = "openDiagnostics"
    /// 最初の画面を出したら「エアリーを探す」を押す（`-startScan YES`）
    static let startScan = "startScan"
    /// 最初の画面の「詳しい設定」（IP アドレスの入力）を開いておく（`-openDetails YES`）
    static let openDetails = "openDetails"
    /// 「エアリーを探す」の相手を偽のネットワークにする（`-demoNetwork airy`、`two`、`none`。Debug ビルドだけ。`DemoNetwork`）
    static let demoNetwork = "demoNetwork"
    /// アプリの時計を、起動したときにこの時刻だったことにして進める（`-demoClock 13:00`。Debug ビルドだけ。`AppClock`）
    static let demoClock = "demoClock"
}

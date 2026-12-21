/// このアプリが読み書きする EPC（docs/airy-protocol.md §1–§6）
public enum AiryEPC {
    // 機器オブジェクト（0x013001）
    /// 主電源（動作状態）。`0x30` ON、`0x31` OFF
    public static let power: UInt8 = 0x80
    /// メーカ異常コード。値は解釈しない
    public static let faultCode: UInt8 = 0x86
    /// 異常発生状態。`0x41` 異常あり、`0x42` 異常なし
    public static let fault: UInt8 = 0x88
    /// メーカーコード。エアリーは `00 00 88`
    public static let manufacturer: UInt8 = 0x8A
    /// 製造番号。設定のキーを作るのにだけ使い、ログにもデバッグ表示にも出さない
    public static let serialNumber: UInt8 = 0x8D
    /// Get プロパティマップ
    public static let getMap: UInt8 = 0x9F
    /// 運転モード
    public static let mode: UInt8 = 0xB0
    /// 除湿モード時の相対湿度設定値（%）。公式アプリの除湿の弱・中・強
    public static let dehumidifyHumidity: UInt8 = 0xB4
    /// 外気温度（符号付き、`0x7E` は測定不能）
    public static let outdoorTemperature: UInt8 = 0xBE
    /// エアリーの状態（custom MRA）。2バイト目がおでかけ
    public static let status: UInt8 = 0xF0
    /// 系統ごとの設定（7 バイトのグループが並ぶ）
    public static let channels: UInt8 = 0xF1
    /// 機器の構成らしいもの（53 バイト）。分かっているのは、先頭にある系統の種類だけ（`AiryF2`）。
    /// **`F2[40..51]` は製造番号**なので、先頭の 5 バイトだけを持ち、全体はログにもデバッグ表示にも出さない
    public static let layout: UInt8 = 0xF2
    /// 系統ごとの設定らしいもの（36 バイト）。分かっているのは人感連動だけ（`AiryF3`）
    public static let channelOptions: UInt8 = 0xF3
    /// おすすめタイマーの時間帯のうち、系統 A と B の分（`AiryTimerBlock`）
    public static let timerSchedulesAB: UInt8 = 0xF4
    /// おすすめタイマーの時間帯のうち、系統 C と D の分。公式アプリは 0xF4 と同じ SetC で送る
    public static let timerSchedulesCD: UInt8 = 0xF5
    /// 壁のリモコンの設定が入っているらしいもの（173 バイト）。分かっているのは、`F9[154]` がピークカット（`01` ON、`00` OFF）であることだけ。
    /// ネットワークから `F9[154]` を書いても、ピークカットにはならなかった（docs/airy-protocol.md §5）ので、読むだけにする
    public static let peakCut: UInt8 = 0xF9
    /// 系統ごとの室温
    public static let roomTemperatures: UInt8 = 0xFA

    // ノードプロファイル（0x0EF001）
    /// 自ノードインスタンスリスト S
    public static let instanceList: UInt8 = 0xD6
    /// 識別番号。機器ごとに一意で、公開してはいけない値。0x8D が読めないときに、設定のキーを作るのにだけ使う
    public static let identificationNumber: UInt8 = 0x83

    /// 定期の読み出しで1回の Get にまとめる 12 個。公式アプリが 30 秒ごとに読むものと同じ（docs/airy-protocol.md §9）
    public static let pollSet: [UInt8] = [0x80, 0x88, 0x86, 0xB0, 0xB4, 0xBE, 0xF0, 0xF1, 0xF3, 0xFA, 0xF4, 0xF5]
}

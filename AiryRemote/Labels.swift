import AiryKit
import SwiftUI

// 画面に出す言葉。公式アプリの用語に合わせる（CLAUDE.md「用語」）。
// 知らない値は丸めずに、生の値を添えて「不明」と出す

extension AiryOperation {
    var text: String {
        switch self {
        case .on: "通常運転"
        case .keep: "キープ"
        case .off: "停止"
        case .unknown(let byte): "不明（\(hex(byte))）"
        }
    }

    /// 冷房の間のベースの系統（`resting`）が止まっているときは、止めているのがエアリーだと分かるように言う
    func text(resting: Bool) -> String {
        resting && self == .off ? "冷房では停止" : text
    }

    var tint: Color {
        switch self {
        case .on: .green
        case .keep: .orange
        case .off, .unknown: .secondary
        }
    }

    /// 系統のタイルの「運転」の切り替えが ON か。ON なのは通常運転のときだけ
    ///
    /// キープは OFF の側に入れる（公式アプリの「OFF／キープ」と同じまとめ方）。キープを書くことはしない。
    /// 知らない値も OFF の側に出す（切り替えには2つの位置しかない）。どちらも、ON にすると 0x31 を書く。
    /// 運転状態の札は、キープや生の値をそのまま出す
    var runSwitchIsOn: Bool {
        switch self {
        case .on: true
        case .off, .keep, .unknown: false
        }
    }
}

extension UpdateMode {
    /// 設定画面の「壁のリモコンでの変更」の値
    var text: String {
        switch self {
        case .polling, .couldNotJoin: "定期的な読み込みで反映"
        case .waiting: "通知を待っています"
        case .announced: "通知ですぐに反映"
        }
    }

    /// その下の説明。どのモードでも、定期の読み出しを続けていることを言う
    func explanation(pollSeconds: Int) -> String {
        switch self {
        case .polling:
            "快適エアリーの状態を \(pollSeconds) 秒ごとに読み込んでいます。壁のリモコンで変えたことは、次に読み込んだときに画面に出ます。"
        case .couldNotJoin:
            "快適エアリーからの通知を受け取る準備ができませんでした。\(pollSeconds) 秒ごとに読み込んで、画面に出しています。"
        case .waiting:
            "快適エアリーからの通知が届いていません。届くまでは、\(pollSeconds) 秒ごとに読み込んで、画面に出します。"
                + "家のネットワークの設定によっては、通知は届きません。"
        case .announced(let last):
            "快適エアリーからの通知を受け取っています（最後は \(last.formatted(date: .omitted, time: .standard))）。"
                + "室温など、通知されない値のために、\(pollSeconds) 秒ごとの読み込みも続けています。"
        }
    }
}

extension ChannelControl {
    /// 失敗した操作を並べるときの名前
    var text: String {
        switch self {
        case .operation: "運転"
        case .setpoint: "設定温度"
        case .fan: "風量"
        case .timer: "おすすめタイマー"
        }
    }
}

extension AiryTimerMode {
    var text: String {
        switch self {
        case .heating: "暖房"
        case .cooling: "冷房・除湿"
        }
    }
}

extension AiryTimerPreset {
    /// 公式アプリの呼び名
    var text: String {
        switch self {
        case .allDay: "一日中型"
        case .night: "夜型"
        case .morningAndNight: "朝夜型"
        }
    }
}

extension AiryTimerSchedule {
    /// 生活パターンの名前。どれとも違えば「オリジナル」
    func name(for mode: AiryTimerMode) -> String {
        AiryTimerPreset.matching(self, for: mode)?.text ?? "オリジナル"
    }

    /// 通常運転の時間を並べたもの。「05:00–10:00、16:00–23:00」
    var summary: String {
        switch onSlots.count {
        case 0: "一日中キープ"
        case Self.slotCount: "一日中通常運転"
        default: spans.map(\.text).joined(separator: "、")
        }
    }

    /// 通常運転の長さの合計
    var totalText: String {
        onSlots.isEmpty ? "なし" : Self.durationText(onSlots.count)
    }

    /// マスの数を長さにしたもの。「1時間30分」
    static func durationText(_ count: Int) -> String {
        let (hours, minutes) = minutes(at: count).quotientAndRemainder(dividingBy: 60)
        return [hours > 0 ? "\(hours)時間" : nil, minutes > 0 ? "\(minutes)分" : nil].compactMap { $0 }.joined()
    }

    /// マスが始まる時刻。48 は「24:00」
    static func timeText(at slot: Int) -> String {
        let minutes = minutes(at: slot)
        return String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
}

extension AiryTimerSpan {
    /// 「05:00–10:00」。日付をまたぐなら「22:00–翌06:00」
    var text: String {
        count == AiryTimerSchedule.slotCount ? "一日中" : "\(startText)–\(endText)"
    }

    var startText: String { AiryTimerSchedule.timeText(at: start) }

    var endText: String {
        let last = start + count
        return last > AiryTimerSchedule.slotCount
            ? "翌\(AiryTimerSchedule.timeText(at: end))"
            : AiryTimerSchedule.timeText(at: last)
    }

    var durationText: String { AiryTimerSchedule.durationText(count) }
}

extension AiryPower {
    var text: String {
        switch self {
        case .on: "ON"
        case .off: "OFF"
        case .unknown(let byte): "不明（\(hex(byte))）"
        }
    }
}

extension AiryFan {
    var text: String {
        switch self {
        case .auto: "自動"
        case .low: "弱"
        case .high: "強"
        case .unknown(let byte): "不明（\(hex(byte))）"
        }
    }
}

extension AiryToggle {
    var text: String {
        switch self {
        case .on: "ON"
        case .off: "OFF"
        case .unknown(let byte): "不明（\(hex(byte))）"
        }
    }
}

extension AiryDehumidifyStrength {
    var text: String {
        switch self {
        case .weak: "弱"
        case .medium: "中"
        case .strong: "強"
        case .other(let percent): "\(percent)%"
        }
    }
}

extension AiryMode {
    /// 表示。名前の無い値は、生の値を添えて「その他（0x40）」
    var text: String { bracketed(parts) }

    /// 名前と、括弧に入れて添える生の値（名前の無い値のときだけ）
    fileprivate var parts: (name: String, detail: String?) {
        switch self {
        case .heating: ("暖房", nil)
        case .cooling: ("冷房", nil)
        case .dehumidify: ("除湿", nil)
        case .other(0x41): ("自動", nil)
        case .other(0x45): ("送風", nil)
        case .other(let byte): ("その他", hex(byte))
        }
    }

    /// 全体のタイルで、運転モードに添える記号
    var symbol: String {
        switch self {
        case .heating: "flame.fill"
        case .cooling: "snowflake"
        case .dehumidify: "drop.fill"
        case .other: "fan"
        }
    }

    var tint: Color {
        switch self {
        case .heating: .orange
        case .cooling: .blue
        case .dehumidify: .teal
        case .other: .secondary
        }
    }
}

extension AiryModeSetting {
    var text: String {
        switch self {
        case .heating: "暖房"
        case .cooling: "冷房"
        case .dehumidify(let strength): "除湿（\(strength.text)）"
        }
    }
}

extension AiryUnit {
    /// 運転モード（0xB0）の表示。除湿なら強さ（0xB4）を添えて「除湿（中）」。公式アプリの5つ以外（自動、送風など）もそのまま出す
    var modeText: String { bracketed(modeParts) }

    /// 運転モードを、名前と、括弧に入れて添える言葉に分けたもの。全体のタイルは名前を大きく、添える言葉を小さく出す。
    /// 添えるのは、除湿なら強さ（0xB4）、名前の無い値なら 0xB0 の生の値。つなげると `modeText` になる
    var modeParts: (name: String, detail: String?) {
        guard let mode else { return ("—", nil) }
        return mode == .dehumidify ? (mode.parts.name, dehumidifyStrength?.text ?? "—") : mode.parts
    }
}

/// 名前に、添える言葉を括弧で付ける。「除湿 中」と並べると「除湿中」と読めてしまうので、括弧は省かない
private func bracketed(_ parts: (name: String, detail: String?)) -> String {
    parts.detail.map { "\(parts.name)（\($0)）" } ?? parts.name
}

extension AiryChannel {
    /// 利用者が名前を付けていないときの呼び名
    var defaultName: String { "系統 \(label)" }
}

extension AiryError {
    /// 失敗を画面に出すときの言葉。`description` は調べるときの言葉（EPC を「書く」「読む」）なので、画面にはこちらを出す。
    /// どの値で起きたかは、問い合わせのときの手がかりとして、末尾に番号（EPC）だけ添える
    var userText: String {
        switch self {
        case .noResponse: "快適エアリーから応答がありません"
        case .notAnAiry: "快適エアリーではありません"
        case .rejected(let epcs): "快適エアリーに受け付けられませんでした（\(Self.codes(epcs))）"
        case .unconfirmed(let epcs): "送りましたが、反映されたか確かめられませんでした（\(Self.codes(epcs))）"
        case .notApplied(let epcs): "送りましたが、快適エアリーの設定は変わりませんでした（\(Self.codes(epcs))）"
        case .unreadable(let epc): "快適エアリーの状態を読み込めませんでした（\(hex(epc))）"
        case .malformed(let epc): "快適エアリーから、想定と違う値が返りました（\(hex(epc))）"
        case .noSuchChannel: "この系統はありません"
        case .setpointOutOfRange(let value, let range):
            "設定温度 \(value)℃ は、設定した範囲（\(range.lowerBound)〜\(range.upperBound)℃）の外です"
        case .unwritableValue: "この値は送れません"
        case .sendFailed(_, let message): "送信できませんでした（\(message)）"
        }
    }

    private static func codes(_ epcs: [UInt8]) -> String {
        epcs.map(hex).joined(separator: " ")
    }
}

/// 温度の表示。値が無ければ「—」
func celsius(_ value: Int?) -> String {
    value.map { "\($0)℃" } ?? "—"
}

func hex(_ byte: UInt8) -> String {
    "0x" + String(byte, radix: 16, uppercase: true).leftPadded(to: 2)
}

private extension String {
    func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}

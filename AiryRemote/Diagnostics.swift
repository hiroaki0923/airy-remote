import AiryKit
import EchonetLiteKit
import Foundation
import UIKit

/// 診断情報を、人に渡せる文字にする
///
/// 何を読み、何を落とすかは `AiryDiagnostics`（AiryKit）が決める。ここでは、落とした後の値を並べるだけ。
/// IP アドレス、付けた名前、設定のキーは入れない
enum DiagnosticsReport {
    /// 機器のほかに添えるもの
    struct Context: Equatable {
        var created: Date
        /// アプリのバージョンとビルド番号（`1.0 (12)`）
        var app: String
        /// 端末の型（`iPhone17,3`）と iOS のバージョン
        var device: String
        var demo: Bool
        /// 設定画面の「壁のリモコンでの変更」の値
        var updates: String
        var setpointRange: ClosedRange<Int>
    }

    /// 入れていないもの。画面にも、書き出した文字の最後にも出す
    static let leftOut = "IP アドレス、製造番号、製造年月日、設置場所、積算運転時間、付けた名前"

    static func text(_ diagnostics: AiryDiagnostics, _ context: Context) -> String {
        var lines = [
            "AiryRemote 診断情報",
            "作成: \(timestamp(context.created))",
            "アプリ: \(context.app)",
            "端末: \(context.device)",
            "接続先: \(context.demo ? "デモ" : "家のネットワーク")",
            "機器オブジェクト: 0x\(diagnostics.eoj.description)",
            "見分ける番号: \(keySource(diagnostics.keySource))",
            "壁のリモコンでの変更: \(context.updates)",
            "設定温度の範囲: \(context.setpointRange.lowerBound)〜\(context.setpointRange.upperBound)℃",
            "",
            "ノードプロファイル",
            "D6 " + (diagnostics.instanceList.map { "(\($0.count)) \(Hex.string($0).uppercased())" } ?? "値が返りませんでした"),
            "",
            "機器オブジェクト（読み取れる項目の一覧に載っているもの）",
        ]
        lines += diagnostics.entries.map { "\(Hex.string([$0.epc]).uppercased()) \(value($0.value))" }
        lines += ["", "入れていないもの: \(leftOut)"]
        return lines.joined(separator: "\n") + "\n"
    }

    static func value(_ value: AiryDiagnostics.Value) -> String {
        switch value {
        case .whole(let bytes): "(\(bytes.count)) \(Hex.string(bytes).uppercased())"
        case .head(let bytes, let length): "(\(length)) \(Hex.string(bytes).uppercased()) … 先頭の \(bytes.count) バイトだけ"
        case .lengthOnly(let length): "(\(length)) 長さだけ"
        case .unread: "読み込んでいません"
        case .missing: "値が返りませんでした"
        }
    }

    static func keySource(_ source: AiryIdentity.KeySource) -> String {
        switch source {
        case .serialNumber: "製造番号から作成（番号そのものは保存していません）"
        case .identificationNumber: "識別番号から作成（番号そのものは保存していません）"
        case .address: "読み取れなかったので、IP アドレスから作成"
        case .other: "そのほか"
        }
    }

    /// 端末の時刻で、分まで。どの地域の設定でも同じ形にする
    static func timestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(
            format: "%04d-%02d-%02d %02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0
        )
    }

    /// アプリのバージョンとビルド番号
    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let release = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(release) (\(build))"
    }

    /// 端末の型と iOS のバージョン。端末の名前（持ち主の名前が入っていることがある）は使わない
    @MainActor static var deviceText: String {
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "\(model) / iOS \(UIDevice.current.systemVersion)"
    }
}

/// 診断情報を作った結果
enum DiagnosticsOutcome: Equatable {
    case ready(String)
    /// 作れなかった。利用者に出す言葉
    case failed(String)
}

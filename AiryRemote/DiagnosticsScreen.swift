import SwiftUI
import UIKit

/// 診断情報: 快適エアリーから読み込んだ値を文字にまとめ、内容を見せてから、共有かコピーで渡してもらう
///
/// 自動では送らない。作るのも渡すのも、利用者が押したときだけ
struct DiagnosticsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var outcome: DiagnosticsOutcome?
    @State private var working = false
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                Text("快適エアリーから読み込んだ値を、文字にまとめます。表示や操作がおかしいときに、不具合の報告に添えてください。")
                Text("作るときに、快適エアリーの設定は変えません。このアプリが自動で送ることもありません。内容を確かめてから、共有するかコピーしてください。")
                    .foregroundStyle(.secondary)
            }
            Section {
                Text(DiagnosticsReport.leftOut)
            } header: {
                Text("入れないもの")
            } footer: {
                Text("入るのは、運転の状態、系統ごとの設定、おすすめタイマーの時間帯、室温、快適エアリーの商品コード（型式）、このアプリと iPhone のバージョンです。")
            }
            Section {
                Button {
                    Task { await make() }
                } label: {
                    HStack {
                        Text(outcome == nil ? "診断情報を作る" : "もう一度作る")
                        Spacer()
                        if working { ProgressView() }
                    }
                }
                .disabled(working)
            }
            switch outcome {
            case .ready(let text):
                Section {
                    ShareLink(item: text) {
                        Label("共有", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        UIPasteboard.general.string = text
                        copied = true
                    } label: {
                        Label(copied ? "コピーしました" : "コピー", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                }
                Section {
                    Text(text)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .accessibilityLabel("診断情報の内容")
                } header: {
                    Text("内容")
                }
            case .failed(let message):
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            case nil:
                EmptyView()
            }
        }
        .navigationTitle("診断情報")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // 起動引数 `-openDiagnostics YES` のときは、開いたら作る（画面を確かめるため）。
            // 起動してすぐは、まだつながっていない（デモの用意や最初の読み込みの前）ので、読めるまで少し待つ
            guard UserDefaults.standard.bool(forKey: DefaultsKey.openDiagnostics), outcome == nil else { return }
            for _ in 0..<50 where model.unit == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, outcome == nil else { return }
            await make()
        }
    }

    private func make() async {
        working = true
        copied = false
        outcome = await model.makeDiagnostics()
        working = false
    }
}

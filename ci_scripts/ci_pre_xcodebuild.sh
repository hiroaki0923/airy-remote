#!/bin/sh
# Xcode Cloud が、xcodebuild の各アクションの前に実行する。
# パッケージのテストを回し、落ちたらビルドを止める。回すのは次の 2 つの前:
#   archive             TestFlight に上がるビルド
#   build-for-testing   Test アクションの最初（pull request のワークフロー）
# Test アクションは、この後に test-without-building でアプリのテスト（AiryRemoteTests）をシミュレータで回す。そちらの前では、もう回さない。
#
# パッケージのテスト（EchonetLiteKit、AiryKit、FakeAiryCore）は、Mac だけで動く。3610 を bind せず、ソケットを使うものはループバックとポート 0 で行う。
#
# ci_post_clone.sh と同じく、リポジトリのルートの ci_scripts に置く。
set -eu

case "${CI_XCODEBUILD_ACTION:-}" in
    archive | build-for-testing) ;;
    *) exit 0 ;;
esac

cd "$(dirname "$0")/.."

echo "--- EchonetLiteKit: swift test"
swift test --package-path Packages/EchonetLiteKit

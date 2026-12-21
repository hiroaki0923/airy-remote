#!/bin/sh
# Xcode Cloud が、clone した直後、ビルドの前に実行する。
# Xcode プロジェクトを project.yml から XcodeGen で作り直すので、クラウドのビルドは、コミットされたプロジェクトではなく定義のほうに合う。
#
# リポジトリのルートの ci_scripts に置く（置くだけで実行される。ワークフローの設定は要らない）。
#
# ワークフローの環境変数に、1つだけ入れておく（シークレットにする）:
#   DEVELOPMENT_TEAM   10 文字の Team ID。手元では Config/Signing.local.xcconfig に書いているもの
#
# ビルド番号は、Xcode Cloud が数える CI_BUILD_NUMBER を使う。App Store Connect は、受け付けたことのある番号を断る。
# 手元から上げた番号とぶつかったら、ワークフローで次のビルド番号を上げる。
#
# 証明書とプロファイルは Xcode Cloud が持つ。このリポジトリにも、このスクリプトにも、鍵の類は置かない。
set -eu

# Config/Signing.local.xcconfig を書き換える。手元では、そのファイルは利用者のもの（Team ID が入っている）なので、Xcode Cloud の中でしか動かさない
if [ "${CI:-}" != "TRUE" ] && [ "${CI_XCODE_CLOUD:-}" != "TRUE" ]; then
    echo "Xcode Cloud 用のスクリプト。手元で動かすと Config/Signing.local.xcconfig を上書きするので、動かさない" >&2
    exit 1
fi

cd "$(dirname "$0")/.."

echo "--- XcodeGen を入れる"
brew install xcodegen

echo "--- 署名の設定を書く"
# Config/Signing.xcconfig が、このファイルをあれば読み込む（後に書いた定義が勝つ）
local=Config/Signing.local.xcconfig
: > "$local"
if [ -n "${DEVELOPMENT_TEAM:-}" ]; then
    echo "DEVELOPMENT_TEAM = $DEVELOPMENT_TEAM" >> "$local"
else
    echo "ワークフローに DEVELOPMENT_TEAM が無い。アーカイブは署名されない" >&2
fi
if [ -n "${CI_BUILD_NUMBER:-}" ]; then
    echo "CURRENT_PROJECT_VERSION = $CI_BUILD_NUMBER" >> "$local"
fi
# 値はログに出さない
echo "--- 書いた設定:"
sed -E 's/= .*/= <設定済み>/' "$local"

echo "--- AiryRemote.xcodeproj を作る"
xcodegen generate

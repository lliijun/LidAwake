#!/bin/bash
# 构建「合盖常醒 2.0」：编译、组装 .app、签名、校验。
#
# 用法：./build.sh
# 说明：只构建当前机器的架构；编译警告一律视为错误（与 1.0 的 -warnings-as-errors 一致）。
set -euo pipefail
cd "$(dirname "$0")"

ARCH="$(uname -m)"
APP_NAME="合盖常醒.app"
app="$PWD/$APP_NAME"
staging="$(mktemp -d "$PWD/.build.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/$APP_NAME"

echo "==> 编译（${ARCH}，警告视为错误）"
swift build -c release --arch "${ARCH}" --scratch-path ".build/arch-${ARCH}" -Xswiftc -warnings-as-errors

echo "==> 组装应用包"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Info.plist "$bundle/Contents/Info.plist"
cp ".build/arch-${ARCH}/release/LidAwake" "$bundle/Contents/MacOS/LidAwake"
cp ".build/arch-${ARCH}/release/lidawake-helper" "$bundle/Contents/Resources/lidawake-helper"
cp Resources/local.lidawake.mac.helper.plist "$bundle/Contents/Resources/"
cp Resources/install-helper.sh "$bundle/Contents/Resources/"
cp Resources/uninstall-helper.sh "$bundle/Contents/Resources/"
chmod 0755 "$bundle/Contents/Resources/lidawake-helper" \
          "$bundle/Contents/Resources/install-helper.sh" \
          "$bundle/Contents/Resources/uninstall-helper.sh"

echo "==> 签名（本机 ad-hoc 签名）"
codesign --force --sign - "$bundle/Contents/Resources/lidawake-helper"
codesign --force --sign - "$bundle/Contents/MacOS/LidAwake"
codesign --force --sign - "$bundle"
codesign --verify --strict --verbose=2 "$bundle"

echo "==> 替换应用包"
if [[ -d "$app" ]]; then
    mv "$app" "$staging/previous.app"
fi
if ! mv "$bundle" "$app"; then
    if [[ -d "$staging/previous.app" ]]; then mv "$staging/previous.app" "$app"; fi
    exit 1
fi

printf '%s\n' "$app"

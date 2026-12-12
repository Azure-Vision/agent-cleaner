#!/bin/bash
# 编译并打包成「清理大师.app」。
#   ./build.sh              给本机用
#   ./build.sh --release    同时支持 Apple 芯片和 Intel，并生成 CleanMaster.zip 和 CleanMaster.dmg（需要完整的 Xcode）
#
# 可选环境变量（仅发布者需要）：
#   SIGN_IDENTITY    Developer ID Application 证书名，不设则用临时签名
#   NOTARY_PROFILE   notarytool 的钥匙串配置名，设了就提交苹果公证
set -euo pipefail
cd "$(dirname "$0")"

if [ "${1:-}" = "--release" ]; then ARCHS=(--arch arm64 --arch x86_64); else ARCHS=(); fi
swift build -c release ${ARCHS[@]+"${ARCHS[@]}"}
BIN="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)/CleanMaster"

APP="清理大师.app"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swift Support/icon.swift "$TMP/AppIcon.iconset"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp "$BIN" "$APP/Contents/MacOS/CleanMaster"
strip -S -x "$APP/Contents/MacOS/CleanMaster"   # 去掉调试信息，里面有编译者的本机路径
if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force --options runtime --timestamp --entitlements Support/entitlements.plist --sign "$SIGN_IDENTITY" "$APP"
else
    codesign --force --sign - "$APP"
fi
echo "完成：$APP"

if [ "${1:-}" = "--release" ]; then
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        ditto -c -k --keepParent "$APP" "$TMP/notarize.zip"
        xcrun notarytool submit "$TMP/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$APP"
    fi
    rm -f CleanMaster.zip
    ditto -c -k --keepParent "$APP" CleanMaster.zip
    echo "完成：CleanMaster.zip"

    mkdir "$TMP/dmg"
    ditto "$APP" "$TMP/dmg/$APP"
    ln -s /Applications "$TMP/dmg/Applications"
    hdiutil create -quiet -ov -volname "清理大师" -srcfolder "$TMP/dmg" -format UDZO CleanMaster.dmg
    if [ -n "${SIGN_IDENTITY:-}" ]; then codesign --force --timestamp --sign "$SIGN_IDENTITY" CleanMaster.dmg; fi
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        xcrun notarytool submit CleanMaster.dmg --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple CleanMaster.dmg
    fi
    echo "完成：CleanMaster.dmg"
fi

#!/bin/bash
set -euo pipefail
go_bin="$(command -v go || true)"
if [[ ! -x "$go_bin" ]]; then echo "Для сборки нужен Go 1.26.5 или новее." >&2; exit 1; fi
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$go_bin")"
export GOTOOLCHAIN=local GOWORK=off
umask 022
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo "Для этой сборки нужен Mac." >&2
  exit 1
fi
if ! xcode-select -p >/dev/null 2>&1; then
  echo "Установи инструменты Apple командой xcode-select --install и повтори сборку." >&2
  exit 1
fi
version="$(cat VERSION)"
[[ "$version" = "$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)" ]]
python3 Scripts/audit.py
out="$(mktemp -d -t zab-restore)"
trap 'rm -rf "$out"' EXIT
export MACOSX_DEPLOYMENT_TARGET=13.0
echo "Проверяю импорт, сравнение, обработку IPA и очередь…"
xcrun --sdk macosx swiftc -swift-version 5 Sources/{Inventory,Configurator,PackageInspector,Transfer,PurchaseCatalog,PurchaseTransfer,USBProtocol,DirectUSB}.swift USBHelper/{AFC,Installation}.swift Tests/*.swift -o "$out/check"
"$out/check"
echo "Собираю приложение…"
xcrun --sdk macosx swiftc -swift-version 5 -typecheck -parse-as-library Sources/*.swift
app="$out/ZAB Restore.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Helpers"
echo "Собираю и проверяю встроенный USB-модуль…"
usb="$app/Contents/Helpers/ZABUSB"
for arch in arm64 x86_64; do
  xcrun --sdk macosx swiftc -swift-version 5 -target "$arch-apple-macosx13.0" -O -whole-module-optimization \
    -parse-as-library Sources/{Inventory,PackageInspector,USBProtocol}.swift USBHelper/*.swift -o "$out/usb-$arch"
done
xcrun lipo -create "$out/usb-arm64" "$out/usb-x86_64" -output "$usb"
xcrun lipo "$usb" -verify_arch arm64 x86_64
codesign --force --sign - --options runtime --timestamp=none --identifier io.github.raastaa.ZABRestore.usb "$usb"
codesign --verify --strict --all-architectures "$usb"
digest="$(shasum -a 256 "$usb" | cut -d ' ' -f1)"
plutil -insert ZABUSBSHA256 -string "$digest" "$app/Contents/Info.plist"
echo '{"action":"check"}' | "$usb" | python3 -c 'import json,sys; result=json.load(sys.stdin); assert result=={"action":"check"}, result'
echo "OK • MobileDevice symbols"
helper="$app/Contents/Helpers/ZABPurchases"
echo "Проверяю модуль загрузки покупок…"
(
  cd PurchaseHelper
  "$go_bin" mod download
  "$go_bin" mod verify
  "$go_bin" test -mod=readonly ./...
  for cpu in amd64 arm64; do
    CGO_ENABLED=1 GOOS=darwin GOARCH="$cpu" "$go_bin" build -mod=readonly -trimpath -buildvcs=false -ldflags="-s -w" -o "$out/store-$cpu" .
  done
)
xcrun lipo -create "$out/store-amd64" "$out/store-arm64" -output "$helper"
xcrun lipo "$helper" -verify_arch arm64 x86_64
codesign --force --sign - --timestamp=none --identifier io.github.raastaa.ZABRestore.purchases "$helper"
codesign --verify --strict --all-architectures "$helper"
digest="$(shasum -a 256 "$helper" | cut -d ' ' -f1)"
plutil -insert ZABHelperSHA256 -string "$digest" "$app/Contents/Info.plist"
cp PurchaseHelper/LICENSE-ipatool "$app/Contents/Resources/"
"$helper" --self-test | grep -Fx '{"kind":"offline"}'
xcrun --sdk macosx swift Scripts/Icon.swift "$out/AppIcon.iconset"
iconutil -c icns -o "$app/Contents/Resources/AppIcon.icns" "$out/AppIcon.iconset"
for arch in arm64 x86_64; do
  xcrun --sdk macosx swiftc -swift-version 5 -target "$arch-apple-macosx13.0" -O -whole-module-optimization \
    -parse-as-library Sources/*.swift -o "$out/$arch"
done
xcrun lipo -create "$out/arm64" "$out/x86_64" -output "$app/Contents/MacOS/ZABRestore"
xcrun lipo "$app/Contents/MacOS/ZABRestore" -verify_arch arm64 x86_64
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --options runtime --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
mkdir -p build
if [[ -L build || -L "build/ZAB Restore.app" ]]; then echo "Папка сборки не должна быть ссылкой." >&2; exit 1; fi
if [[ -e "build/ZAB Restore.app" ]]; then
  [[ -f "build/ZAB Restore.app/Contents/Info.plist" ]] || exit 1
  [[ "$(plutil -extract CFBundleIdentifier raw 'build/ZAB Restore.app/Contents/Info.plist')" == io.github.raastaa.ZABRestore ]] || exit 1
  mv 'build/ZAB Restore.app' "$out/previous.app"
fi
ditto "$app" "build/ZAB Restore.app"
codesign --verify --strict "build/ZAB Restore.app"
archive="ZABRestore-$version-macOS.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$out/$archive"
mv -f "$out/$archive" build/
(cd build && shasum -a 256 "$archive" > "$archive.sha256")
echo "Готово — build/ZAB Restore.app"

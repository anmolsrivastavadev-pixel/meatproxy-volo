#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"
identity="${MEATPROXY_SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2; exit}')
fi
if [[ -z "$identity" ]]; then
  echo "Use an Apple Development identity for stable permissions or MEATPROXY_SIGN_IDENTITY=- for an ad hoc build." >&2
  exit 1
fi
swift build -c release
app="${MEATPROXY_APP_PATH:-$PWD/build/meatproxy.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/meatproxy.iconset
swift Scripts/icon.swift .build/meatproxy.iconset
iconutil -c icns .build/meatproxy.iconset -o "$app/Contents/Resources/meatproxy.icns"
cp Info.plist "$app/Contents/"
cp .build/release/meatproxy "$app/Contents/MacOS/"
codesign --force --timestamp=none --sign "$identity" "$app"
codesign --verify --strict "$app"
echo "$app"

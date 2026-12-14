#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"
identity="${VOLO_SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2; exit}')
fi
if [[ -z "$identity" ]]; then
  echo "Use an Apple Development identity for stable permissions or VOLO_SIGN_IDENTITY=- for an ad hoc build." >&2
  exit 1
fi
swift build -c release
app="${VOLO_APP_PATH:-$PWD/build/Volo.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/Volo.iconset
swift Scripts/icon.swift .build/Volo.iconset
iconutil -c icns .build/Volo.iconset -o "$app/Contents/Resources/Volo.icns"
cp Info.plist "$app/Contents/"
cp .build/release/Volo "$app/Contents/MacOS/"
codesign --force --timestamp=none --sign "$identity" "$app"
codesign --verify --strict "$app"
echo "$app"

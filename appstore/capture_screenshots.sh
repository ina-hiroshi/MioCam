#!/bin/bash
# App Store 用・加工なしスクリーンショット自動撮影（6.7" = iPhone 16 Pro Max）
# 各言語の raw 画像を appstore/screenshots/v3/raw/<locale>/ に保存
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -z "${SIM_ID:-}" ]]; then
  SIM_ID="$(xcrun simctl list devices available -j | python3 -c '
import json
import sys

devices = json.load(sys.stdin)["devices"]
matches = [
    device for runtime in reversed(list(devices.values())) for device in runtime
    if device["name"] == "iPhone 16 Pro Max" and device.get("isAvailable")
]
if not matches:
    sys.exit("iPhone 16 Pro Max が見つかりません。SIM_ID を指定してください。")
print(next((d for d in matches if d["state"] == "Booted"), matches[0])["udid"])
')"
fi
BUNDLE_ID="com.itoguchi.MioCam"
DERIVED="$ROOT/.derivedData"

# 撮影する言語（フォルダ名: ja en es pt-BR ko）
LOCALES=(${LOCALES:-ja en es pt-BR ko})

# locale → AppleLanguages コード
locale_to_apple_lang() {
  case "$1" in
    ja) echo "ja" ;;
    en) echo "en" ;;
    es) echo "es" ;;
    pt-BR) echo "pt-BR" ;;
    ko) echo "ko" ;;
    *) echo "$1" ;;
  esac
}

screens=(live_nursery live_livingroom widgets_home widget_large widgets_lock records monitor_list paired_people qr_code)

if [[ -n "${APP_PATH:-}" ]]; then
  APP="$APP_PATH"
else
  if [[ ! -f "$ROOT/MioCam.xcodeproj/project.pbxproj" ]]; then
    echo "==> Xcode プロジェクト生成"
    (cd "$ROOT" && xcodegen generate)
  fi

  echo "==> ビルド中..."
  xcodebuild \
    -project "$ROOT/MioCam.xcodeproj" \
    -scheme MioCam \
    -destination "platform=iOS Simulator,id=$SIM_ID" \
    -derivedDataPath "$DERIVED" \
    build > /dev/null
  APP="$DERIVED/Build/Products/Debug-iphonesimulator/MioCam.app"
fi
if [[ ! -d "$APP" ]]; then
  echo "アプリが見つかりません: $APP" >&2
  exit 1
fi

echo "==> シミュレータ準備..."
xcrun simctl shutdown "$SIM_ID" 2>/dev/null || true
xcrun simctl boot "$SIM_ID"
xcrun simctl bootstatus "$SIM_ID" -b

xcrun simctl status_bar "$SIM_ID" override \
  --time "9:41" \
  --batteryState charged \
  --batteryLevel 100 \
  --wifiBars 3 \
  --cellularMode active \
  --cellularBars 4

for locale in "${LOCALES[@]}"; do
  apple_lang="$(locale_to_apple_lang "$locale")"
  OUT_DIR="$ROOT/appstore/screenshots/v3/raw/$locale"
  mkdir -p "$OUT_DIR"

  echo ""
  echo "==> 言語: $locale ($apple_lang)"

  xcrun simctl spawn "$SIM_ID" defaults write "Apple Global Domain" AppleLanguages -array "$apple_lang"
  xcrun simctl spawn "$SIM_ID" defaults write "Apple Global Domain" AppleLocale -string "$apple_lang"

  xcrun simctl uninstall "$SIM_ID" "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl install "$SIM_ID" "$APP"
  xcrun simctl privacy "$SIM_ID" grant notifications "$BUNDLE_ID" 2>/dev/null || true

  for screen in "${screens[@]}"; do
    outfile_name="$screen.png"
    echo "  撮影: $screen"
    xcrun simctl launch --terminate-running-process "$SIM_ID" "$BUNDLE_ID" \
      -AppStoreScreenshot "$screen" -AppleLanguages "($apple_lang)"
    sleep 4
    outfile="$OUT_DIR/$outfile_name"
    xcrun simctl io "$SIM_ID" screenshot "$outfile"
    echo "    → $outfile"
  done

done

xcrun simctl status_bar "$SIM_ID" clear 2>/dev/null || true

echo ""
echo "完了: appstore/screenshots/v3/raw/ に ${#LOCALES[@]} 言語 × ${#screens[@]} 枚を保存しました。"

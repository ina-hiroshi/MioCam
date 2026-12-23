#!/usr/bin/env bash
#
# MioCam iOS 完全自動ビルド & App Store Connect (TestFlight) アップロード
#
# これ1コマンドで: XcodeGen 生成 -> アーカイブ -> IPA 書き出し -> TestFlight アップロード
# アーカイブは自動署名、IPA の書き出しは手動署名。
#
# 事前準備:
#   - ../TsureBen/ios/.appstore.env が設定済みであること
#   - App Store Connect に Bundle ID com.itoguchi.MioCam の App レコードがあること
#   - xcodegen がインストールされていること
#
# 使い方:
#   ./scripts/upload-testflight.sh
#   ./scripts/upload-testflight.sh 2.0.1
#   ./scripts/upload-testflight.sh --no-upload
#
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
ARCHIVE_PATH="$BUILD_DIR/MioCam.xcarchive"
EXPORT_PATH="$BUILD_DIR/export"
EXPORT_OPTIONS="$ROOT_DIR/ExportOptions.plist"
ENV_FILE="${APPSTORE_ENV:-$ROOT_DIR/../TsureBen/ios/.appstore.env}"

MARKETING_VERSION=""
NO_UPLOAD=false
for arg in "$@"; do
  case "$arg" in
    --no-upload) NO_UPLOAD=true ;;
    *)
      if [[ "$arg" == -* || -n "$MARKETING_VERSION" ]]; then
        echo "使い方: $0 [バージョン] [--no-upload]" >&2
        exit 1
      fi
      MARKETING_VERSION="$arg"
      ;;
  esac
done

if [[ ! -f "$ENV_FILE" ]]; then
  echo "ERROR: $ENV_FILE がありません。" >&2
  echo "TsureBen の ios/.appstore.env を設定するか、APPSTORE_ENV でパスを指定してください。" >&2
  exit 1
fi

# shellcheck disable=SC1090
set -a; source "$ENV_FILE"; set +a
: "${ASC_KEY_ID:?ASC_KEY_ID 未設定}"
: "${ASC_ISSUER_ID:?ASC_ISSUER_ID 未設定}"
: "${ASC_KEY_PATH:?ASC_KEY_PATH 未設定}"
ASC_KEY_PATH="${ASC_KEY_PATH/#\~/$HOME}"
if [[ ! -f "$ASC_KEY_PATH" ]]; then
  echo "ERROR: API キーが見つかりません: $ASC_KEY_PATH" >&2
  exit 1
fi

BUILD_NUMBER="$(date +%Y%m%d%H%M)"

AUTH_ARGS=(
  -allowProvisioningUpdates
  -authenticationKeyPath "$ASC_KEY_PATH"
  -authenticationKeyID "$ASC_KEY_ID"
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"
)

if ! xcodebuild -showsdks 2>/dev/null | grep -qi "iphoneos"; then
  echo "ERROR: iOS プラットフォームが未インストールです。次を実行してください:" >&2
  echo "  xcodebuild -downloadPlatform iOS" >&2
  exit 1
fi

if [[ -n "$MARKETING_VERSION" ]]; then
  echo "==> バージョン ${MARKETING_VERSION} に更新"
  sed -i '' "s/MARKETING_VERSION: \".*\"/MARKETING_VERSION: \"${MARKETING_VERSION}\"/" "$ROOT_DIR/project.yml"
  echo "$MARKETING_VERSION" > "$ROOT_DIR/VERSION"
fi

echo "==> 1/4 Xcode プロジェクト生成"
cd "$ROOT_DIR"
xcodegen generate

echo "==> 2/4 アーカイブ作成 (build $BUILD_NUMBER)"
rm -rf "$ARCHIVE_PATH" "$EXPORT_PATH"
mkdir -p "$BUILD_DIR"
VERSION_OVERRIDE=(CURRENT_PROJECT_VERSION="$BUILD_NUMBER")
[[ -n "$MARKETING_VERSION" ]] && VERSION_OVERRIDE+=(MARKETING_VERSION="$MARKETING_VERSION")

xcodebuild \
  -scheme MioCam \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  -derivedDataPath "$BUILD_DIR/DerivedData" \
  "${AUTH_ARGS[@]}" \
  "${VERSION_OVERRIDE[@]}" \
  archive

APP_PROFILE="${MIOCAM_APP_PROFILE:-MioCam AppStore 20261223}"
WIDGET_PROFILE="${MIOCAM_WIDGET_PROFILE:-MioCam Widgets AppStore 20261223}"

has_profile() {
  local expected_name="$1" bundle_id="$2"
  local profile decoded profile_name app_id
  for profile in \
    "$HOME/Library/MobileDevice/Provisioning Profiles/"*.mobileprovision \
    "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/"*.mobileprovision; do
    [[ -f "$profile" ]] || continue
    decoded="$(security cms -D -i "$profile" 2>/dev/null)" || continue
    profile_name="$(plutil -extract Name raw -o - - <<< "$decoded" 2>/dev/null)" || continue
    [[ "$profile_name" == "$expected_name" ]] || continue
    app_id="$(plutil -extract Entitlements.application-identifier raw -o - - <<< "$decoded" 2>/dev/null)" || continue
    [[ "${app_id#*.}" == "$bundle_id" ]] && return 0
  done
  return 1
}

missing_signing=false
identities="$(security find-identity -v -p codesigning 2>/dev/null)" || identities=""
if ! grep -Eq '"(iPhone|Apple) Distribution: .*\(NUZ8XA844N\)"' <<< "$identities"; then
  echo "ERROR: キーチェーンにチーム NUZ8XA844N の有効な配布用署名 ID（証明書と秘密鍵の組）がありません。" >&2
  missing_signing=true
fi
if ! has_profile "$APP_PROFILE" com.itoguchi.MioCam; then
  echo "ERROR: アプリ用のプロビジョニングプロファイルが見つかりません: $APP_PROFILE (com.itoguchi.MioCam)" >&2
  missing_signing=true
fi
if ! has_profile "$WIDGET_PROFILE" com.itoguchi.MioCam.Widgets; then
  echo "ERROR: ウィジェット用のプロビジョニングプロファイルが見つかりません: $WIDGET_PROFILE (com.itoguchi.MioCam.Widgets)" >&2
  missing_signing=true
fi
if "$missing_signing"; then
  exit 1
fi

EXPORT_OPTIONS_TEMP="$(mktemp -t miocam-export-options)"
trap 'rm -f "$EXPORT_OPTIONS_TEMP"' EXIT
python3 - "$EXPORT_OPTIONS" "$EXPORT_OPTIONS_TEMP" "$APP_PROFILE" "$WIDGET_PROFILE" <<'PYTHON'
import plistlib
import sys

template, output, app_profile, widget_profile = sys.argv[1:]
with open(template, "rb") as source:
    options = plistlib.load(source)
options["provisioningProfiles"]["com.itoguchi.MioCam"] = app_profile
options["provisioningProfiles"]["com.itoguchi.MioCam.Widgets"] = widget_profile
with open(output, "wb") as target:
    plistlib.dump(options, target)
PYTHON

echo "==> 3/4 IPA 書き出し"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportOptionsPlist "$EXPORT_OPTIONS_TEMP" \
  -exportPath "$EXPORT_PATH"

if "$NO_UPLOAD"; then
  echo "IPA の書き出し完了: $EXPORT_PATH"
  exit 0
fi

echo "==> 4/4 App Store Connect へアップロード"
IPA_PATH="$(ls "$EXPORT_PATH"/*.ipa | head -n1)"
xcrun altool --upload-app \
  --type ios \
  --file "$IPA_PATH" \
  --apiKey "$ASC_KEY_ID" \
  --apiIssuer "$ASC_ISSUER_ID"

echo ""
echo "✅ アップロード完了 (build ${BUILD_NUMBER})"
echo "   App Store Connect → MioCam → TestFlight で処理完了を待ってください（5〜30分）"

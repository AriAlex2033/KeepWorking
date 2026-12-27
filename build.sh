#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
if [ -d /Applications/Xcode.app/Contents/Developer ]; then export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"; fi
BUILD_DIR="$PROJECT_DIR/.build"
# Default local releases use one Developer ID signed service. Never silently
# downgrade a package to per-session authorization when signing is unavailable.
if [[ -z "${KW_SHARED_CONTROL:-}" ]]; then
  KW_SHARED_CONTROL=1
  if [[ "${KW_SIGN_IDENTITY:-}" == "-" || -n "${KW_QUALIFICATION_DIR:-}" ]]; then KW_SHARED_CONTROL=0; fi
fi
if [[ "$KW_SHARED_CONTROL" == 1 ]]; then
  if [[ -z "${KW_SIGN_IDENTITY:-}" ]]; then
    KW_SIGN_IDENTITY=$(/usr/bin/security find-identity -v -p codesigning | /usr/bin/awk '/"Developer ID Application:/ {id=$2; count++} END {if(count==1)print id}')
    if [[ ! "$KW_SIGN_IDENTITY" =~ ^[0-9a-fA-F]{40}$ ]]; then
      echo '请用 KW_SIGN_IDENTITY 指定唯一的 Developer ID Application 签名身份。' >&2
      exit 2
    fi
  fi
  export KW_SIGN_IDENTITY
  DIST_DIR="${KW_DIST_DIR:-$PROJECT_DIR/dist}"
elif [[ "$KW_SHARED_CONTROL" == 0 ]]; then
  DIST_DIR="${KW_DIST_DIR:-$BUILD_DIR/legacy-only}"
else
  exit 2
fi
APP_NAME="干活不能停"
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p "$BUILD_DIR/module-cache-v2" "$DIST_DIR"
STAGING_DIR="$(mktemp -d "$BUILD_DIR/v2.XXXXXX")"
APP_DIR="$STAGING_DIR/$APP_NAME.app"
RES="$APP_DIR/Contents/Resources"
mkdir -p "$APP_DIR/Contents/MacOS" "$RES"
cp Resources/{AppIcon.icns,Ari.png} "$RES/"
if [[ "${KW_SIGN_IDENTITY:--}" == "-" ]]; then cp Resources/session.sh "$RES/"; fi
cp Resources/FanTranslations.json Resources/{Dashboard,History,Other,Overview,PowerHelper,PowerStrings,Preferences,Prompts,Shared}.tsv "$RES/"
for locale in zh-Hans zh-Hant en ja ko de fr es pt; do
  mkdir -p "$RES/$locale.lproj"
  name="Keep Working"
  if [[ "$locale" == zh-Hans ]]; then name="干活不能停"; fi
  if [[ "$locale" == zh-Hant ]]; then name="幹活不能停"; fi
  printf '"CFBundleDisplayName" = "%s";\n"CFBundleName" = "%s";\n' "$name" "$name" > "$RES/$locale.lproj/InfoPlist.strings"
done
helper_hash=$(/usr/bin/shasum -a 256 "Resources/session.sh")
printf 'let bundledSessionScriptSHA256 = "%s"\n' "${helper_hash%% *}" > "$STAGING_DIR/SessionDigest.swift"
cooling_args=()
if [[ -n "${KW_QUALIFICATION_DIR:-}" ]]; then
  [[ -d "$KW_QUALIFICATION_DIR" && -n "${KW_SIGN_IDENTITY:-}" && "$KW_SIGN_IDENTITY" != "-" ]] || exit 2
  xcrun swiftc -parse-as-library -module-cache-path "$BUILD_DIR/module-cache-v2" Tests/Cooling/Compatibility.swift -o "$STAGING_DIR/check-board"
  "$STAGING_DIR/check-board" "$KW_QUALIFICATION_DIR"/*.json > "$STAGING_DIR/Boards.swift"
  cooling_args=(-D QUALIFIED_COOLING "$STAGING_DIR/Boards.swift")
fi
if [[ "${KW_SIGN_IDENTITY:--}" == "-" ]]; then
  cooling_args=(-D LOCAL_COOLING)
fi
sign_args=()
if [[ "$KW_SHARED_CONTROL" == 1 ]]; then
  [[ "${KW_SIGN_IDENTITY:--}" != "-" && -z "${KW_QUALIFICATION_DIR:-}" ]] || exit 2
  cooling_args=(-D SHARED_CONTROL)
  sign_args=(--timestamp=none)
  bash "$PROJECT_DIR/ControlHelper/embed.sh" "$APP_DIR"
else
  bash "$PROJECT_DIR/FanHelper/embed.sh" "$APP_DIR" ${cooling_args[@]+"${cooling_args[@]}"}
  cooling_hash=$(/usr/bin/shasum -a 256 "$APP_DIR/Contents/MacOS/KWCooling")
  printf 'let bundledCoolingSHA256 = "%s"\n' "${cooling_hash%% *}" >> "$STAGING_DIR/SessionDigest.swift"
fi
xcrun clang -target arm64-apple-macosx13.0 -isysroot "$SDK_PATH" -fobjc-arc -O2 \
  -c Sources/PanelHold.m -o "$STAGING_DIR/PanelHold.o"
xcrun swiftc -j 2 -swift-version 5 -D KW_PANEL_HOLD -import-objc-header Sources/PanelHold.h \
  -framework QuartzCore "$STAGING_DIR/PanelHold.o" "${SWIFT_OPT:--O}" -sdk "$SDK_PATH" -target arm64-apple-macosx13.0 \
  -module-cache-path "$BUILD_DIR/module-cache-v2" \
  -framework AppKit -framework SwiftUI -framework IOKit -framework Network -framework ServiceManagement -framework Carbon \
  Sources/*.swift ${cooling_args[@]+"${cooling_args[@]}"} "$STAGING_DIR/SessionDigest.swift" -o "$APP_DIR/Contents/MacOS/LidStay"
cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"
if [[ "$KW_SHARED_CONTROL" == 1 ]]; then
  cp "使用说明.txt" "$RES/使用说明.txt"
else
  printf '旧版开发测试包，不支持共享后台授权。请使用签名版。\n' > "$RES/使用说明.txt"
fi
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"
plutil -lint "$APP_DIR/Contents/Info.plist"
/bin/sh -n "Resources/session.sh"
if [[ "$KW_SHARED_CONTROL" != 1 ]]; then bash "$PROJECT_DIR/PowerHelper/embed.sh" "$APP_DIR"; fi
if [[ -n "${KW_RELEASE_REPO:-}" ]]; then
  [[ "$KW_RELEASE_REPO" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]*/[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || exit 2
  plutil -insert KWReleaseRepository -string "$KW_RELEASE_REPO" "$APP_DIR/Contents/Info.plist"
fi
codesign --force --sign "${KW_SIGN_IDENTITY:--}" --options runtime ${sign_args[@]+"${sign_args[@]}"} "$APP_DIR"
codesign --verify --deep --strict --verbose=2 "$APP_DIR"
if [[ "$KW_SHARED_CONTROL" == 1 ]]; then bash Tests/Shared/verify-package.sh "$APP_DIR"; fi
if [ -d "$DIST_DIR/$APP_NAME.app" ]; then
  mv "$DIST_DIR/$APP_NAME.app" "$STAGING_DIR/previous.app"
fi
mv "$APP_DIR" "$DIST_DIR/$APP_NAME.app"
/usr/bin/python3 -B Tools/package_app.py "$DIST_DIR/$APP_NAME.app" "$STAGING_DIR/$APP_NAME-2.0.0-beta.10.zip"
mv "$STAGING_DIR/$APP_NAME-2.0.0-beta.10.zip" "$DIST_DIR/"
printf '构建完成 %s\n' "$DIST_DIR/$APP_NAME.app"

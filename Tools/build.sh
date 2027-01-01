#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build .cache tmp
export TMPDIR="$PWD/tmp/" CLANG_MODULE_CACHE_PATH="$PWD/.cache" SWIFT_MODULECACHE_PATH="$PWD/.cache"
compile() { xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$@"; }
output="../Output/SkyMouse.app"
mode="${1:-}"
previous="${SKYMOUSE_PREVIOUS_APP:-}"
case "$mode" in
  --distribution|--publish)
    if [[ -z "${SKYMOUSE_SIGN_IDENTITY:-}" || "$SKYMOUSE_SIGN_IDENTITY" == "-" ]]; then
      echo "正式发行必须设置 SKYMOUSE_SIGN_IDENTITY 为 Developer ID Application 身份。不会使用临时签名。"
      exit 1
    fi
    if [[ -z "$previous" && -d "$output" ]]; then
      codesign --verify --deep --strict "$output"
      if ! codesign -dv "$output" 2>&1 | grep -Fx 'Signature=adhoc' >/dev/null; then
        previous="$output"
      else
        echo "首次从本机临时签名迁移到发行身份，可能需要重新授权。"
      fi
    fi
    archive=.build/distribution/SkyMouse.zip
    if [[ "$mode" == --publish ]]; then
      release="SkyMouse-v$(plutil -extract CFBundleShortVersionString raw Info.plist)-$(date +%Y%m%d)"
      archive="../Output/$release/$release.zip"
      if [[ -e "$archive" ]]; then echo "已存在 $archive，未覆盖。"; exit 1; fi
    fi
    ;;
  --stage) archive=.build/SkyMouse-release.zip ;;
  "") bundle=.build/SkyMouse-dev.app ;;
  *) echo "参数应为 --stage、--distribution 或 --publish"; exit 1 ;;
esac
compile CursorVisibility.swift CursorVisibilityTests.swift -o .build/cursor-tests
.build/cursor-tests
compile FullScreenEdge.swift FullScreenEdgeTests.swift -o .build/fullscreenedge-tests
.build/fullscreenedge-tests
compile Startup.swift StartupTests.swift -o .build/startup-tests
.build/startup-tests
compile -warnings-as-errors ReleaseGuard.swift ReleaseGuardTests.swift -o .build/release-tests
.build/release-tests
compile Motion.swift MotionTests.swift -o .build/motiontests
.build/motiontests
compile Delivery.swift DeliveryTests.swift -o .build/deliverytests
.build/deliverytests
compile -O -whole-module-optimization Motion.swift Delivery.swift PacingTests.swift -o .build/pacing-tests
.build/pacing-tests
compile -O -whole-module-optimization Motion.swift Delivery.swift Zoom.swift ZoomTests.swift -o .build/zoomtests
.build/zoomtests
compile -O -whole-module-optimization Motion.swift Delivery.swift Zoom.swift RefreshTests.swift -o .build/refresh-tests
.build/refresh-tests
compile -O -whole-module-optimization Motion.swift Delivery.swift Zoom.swift ExternalMouse.swift WheelTests.swift -o .build/wheel-tests
.build/wheel-tests
compile ButtonKeys.swift ButtonKeysTests.swift -o .build/buttontests
.build/buttontests
compile -O MenuDetector.swift FriendDetector.swift DialogDetector.swift DetectorFixtures.swift MenuDetectorTests.swift -o .build/detectortests
.build/detectortests
compile -O -whole-module-optimization MenuDetector.swift FriendDetector.swift DialogDetector.swift DetectorFixtures.swift LivePanels.swift FlightTests.swift -o .build/flighttests
.build/flighttests
compile -O -whole-module-optimization MenuDetector.swift FriendDetector.swift DialogDetector.swift BufferTests.swift -o .build/buffertests
.build/buffertests
compile -O -whole-module-optimization MenuDetector.swift FriendDetector.swift DialogDetector.swift DetectorFixtures.swift DialogTests.swift -o .build/dialogtests
.build/dialogtests
compile -O MenuDetector.swift FriendDetector.swift DialogDetector.swift DetectorFixtures.swift ChatTests.swift -o .build/chattests
.build/chattests
compile -O -whole-module-optimization MenuDetector.swift FriendDetector.swift DialogDetector.swift DetectorFixtures.swift FriendTests.swift -o .build/friendtests
.build/friendtests
compile -O -whole-module-optimization MenuDetector.swift FriendDetector.swift DialogDetector.swift DetectorFixtures.swift PanelLayoutTests.swift -o .build/layouttests
.build/layouttests
compile -O -whole-module-optimization MenuDetector.swift FriendDetector.swift DialogDetector.swift DetectorFixtures.swift SceneryTests.swift -o .build/scenerytests
.build/scenerytests
compile MenuDetector.swift FriendDetector.swift DialogDetector.swift ReturnPolicy.swift ReturnTests.swift -o .build/returntests
.build/returntests
compile -O -whole-module-optimization MenuDetector.swift FriendDetector.swift DialogDetector.swift ReturnPolicy.swift PopupLatencyTests.swift -o .build/popuplatencytests
.build/popuplatencytests
compile -O -whole-module-optimization MenuDetector.swift FriendDetector.swift DialogDetector.swift LivePanels.swift LivePanelTests.swift -o .build/livepaneltests
.build/livepaneltests
compile -O -whole-module-optimization Delivery.swift ButtonKeys.swift MenuDetector.swift FriendDetector.swift DialogDetector.swift ReturnPolicy.swift InputMatrixTests.swift -o .build/inputmatrixtests
.build/inputmatrixtests
compile SetupAccess.swift PermissionTests.swift -o .build/permission-tests
.build/permission-tests
common=(Motion.swift Delivery.swift ButtonKeys.swift Zoom.swift ExternalMouse.swift GameFrame.swift PanelOutput.swift LivePanels.swift DialogDetector.swift MenuDetector.swift FriendDetector.swift EditorProbe.swift ReturnPolicy.swift SetupAccess.swift CursorVisibility.swift FullScreenEdge.swift Bridge.swift)
compile "${common[@]}" WindowTests.swift -o .build/windowtests
.build/windowtests
if [[ -n "$mode" ]]; then
  # Keep signed products in ZIPs, never as another persistent launch target.
  scratch="$(mktemp -d .build/package-XXXXXXXX)"
  trap 'if [[ "$scratch" == .build/package-???????? && -d "$scratch" ]]; then rm -r -- "$scratch"; fi' EXIT
  bundle="$scratch/SkyMouse.app"
fi
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$bundle/Contents/Helpers"
cp Info.plist "$bundle/Contents/Info.plist"
# Keep development launches separate from the user's macOS privacy grant.
if [[ -z "$mode" ]]; then
  plutil -replace CFBundleIdentifier -string local.skymouse.scrollbridge.dev "$bundle/Contents/Info.plist"
  plutil -replace CFBundleDisplayName -string 'SkyMouse Dev' "$bundle/Contents/Info.plist"
fi
plutil -lint "$bundle/Contents/Info.plist"
if [[ ! -f .build/SkyMouse.icns || MakeIcon.swift -nt .build/SkyMouse.icns ]]; then
  compile MakeIcon.swift -o .build/icon
  .build/icon .build/SkyMouse.iconset
  iconutil -c icns .build/SkyMouse.iconset -o .build/SkyMouse.icns
fi
cp .build/SkyMouse.icns "$bundle/Contents/Resources/"
helper="$bundle/Contents/Helpers/SkyMouseRelaunch"
compile -O -whole-module-optimization -warnings-as-errors ReleaseGuard.swift SkyMouseRelaunch.swift -o "$helper"
compile -O -whole-module-optimization -warnings-as-errors "${common[@]}" Startup.swift ReleaseGuard.swift LaunchControl.swift PermissionGuide.swift SettingsPanel.swift SkyMouse.swift -o "$bundle/Contents/MacOS/SkyMouse"
if [[ "$mode" == --distribution || "$mode" == --publish ]]; then
  codesign --force --sign "$SKYMOUSE_SIGN_IDENTITY" --options runtime --timestamp "$helper"
  codesign --force --sign "$SKYMOUSE_SIGN_IDENTITY" --options runtime --timestamp "$bundle"
  ./verify-signing.sh --distribution "$bundle" "$previous"
else
  codesign --force --sign - --timestamp=none "$helper"
  codesign --force --sign - --timestamp=none "$bundle"
  echo "本机临时签名，仅供本机测试，重新构建后可能需重新授权。"
fi
codesign --verify --strict --deep --verbose=2 "$bundle"
"$helper" --check
"$bundle/Contents/MacOS/SkyMouse" --check
if [[ -n "$mode" ]]; then
  ditto -c -k --norsrc --noextattr --noacl --keepParent "$bundle" "$scratch/release.zip"
  unzip -tq "$scratch/release.zip"
  mkdir -p "$(dirname "$archive")"
  if [[ "$mode" == --publish ]]; then
    ln "$scratch/release.zip" "$archive"
  else
    mv -f "$scratch/release.zip" "$archive"
  fi
  shasum -a 256 "$archive"
fi

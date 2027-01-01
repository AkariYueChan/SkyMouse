#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p .build .cache tmp
export TMPDIR="$PWD/tmp/" CLANG_MODULE_CACHE_PATH="$PWD/.cache" SWIFT_MODULECACHE_PATH="$PWD/.cache"
if [[ ! -e .build/SkyMouse.icns ]]; then
    echo "请先运行 build.sh 生成应用图标"
    exit 1
fi
common=(Motion.swift Delivery.swift ButtonKeys.swift Zoom.swift ExternalMouse.swift GameFrame.swift PanelOutput.swift LivePanels.swift DialogDetector.swift MenuDetector.swift FriendDetector.swift EditorProbe.swift ReturnPolicy.swift SetupAccess.swift CursorVisibility.swift FullScreenEdge.swift Bridge.swift)
xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "$CLANG_MODULE_CACHE_PATH"  "${common[@]}" Startup.swift ReleaseGuard.swift LaunchControl.swift PermissionGuide.swift SettingsPanel.swift PanelRenderTests.swift -o .build/panel-tests-tool
.build/panel-tests-tool

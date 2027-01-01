#!/bin/bash
# Validate the actual, sealed bundles. Never alter an application's requirements.
set -euo pipefail
expected=local.skymouse.scrollbridge
fail() { echo "$*" >&2; exit 1; }

validate_bundle() {
    local bundle="$1"
    [[ -d "$bundle" ]] || fail "找不到成品 $bundle"
    codesign --verify --deep --strict "$bundle"
    [[ "$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")" == "$expected" ]] ||
        fail "应用标识不匹配。"
    codesign -dv "$bundle" 2>&1 | grep -Fx "Identifier=$expected" >/dev/null ||
        fail "签名中的应用标识不匹配。"
}
requirement() {
    codesign -dr- "$1" 2>&1 | sed -nE 's/^(# )?designated => (.+)$/\2/p'
}
validate_pair() {
    local old="$1" new="$2" left right
    validate_bundle "$old"
    validate_bundle "$new"
    left=$(requirement "$old")
    right=$(requirement "$new")
    [[ -n "$left" && -n "$right" ]] || fail "无法读取签名要求。"
    codesign --verify --strict -R="$left" "$new" &&
        codesign --verify --strict -R="$right" "$old" ||
        fail "新旧身份不兼容，升级可能需要再次授权。"
    echo "两个版本的签名要求双向匹配。"
}
case "${1:-}" in
    --pair)
        [[ $# == 3 ]] || fail "需要旧版和新版的应用路径。"
        validate_pair "$2" "$3"
        ;;
    --distribution)
        bundle="$2"
        validate_bundle "$bundle"
        details=$(codesign -dvvv "$bundle" 2>&1)
        grep -Eq '^Authority=Developer ID Application: ' <<< "$details" || fail "缺少 Developer ID Application 签名。"
        grep -Eq '^TeamIdentifier=[A-Z0-9]{10}$' <<< "$details" || fail "无有效团队标识。"
        grep -Eq '^Timestamp=.+' <<< "$details" || fail "缺少时间戳。"
        grep -Eq '^CodeDirectory .*flags=.*runtime' <<< "$details" || fail "缺少强化运行时。"
        codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$bundle"
        if [[ -n "${3:-}" ]]; then validate_pair "$3" "$bundle"; fi
        echo "发行签名检查通过。公开分发前仍需公证。"
        ;;
    *) fail "用法：verify-signing.sh --distribution 新版 [上次发行版] 或 --pair 旧版 新版" ;;
esac

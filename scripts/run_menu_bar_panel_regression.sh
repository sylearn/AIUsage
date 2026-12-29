#!/bin/bash
# 菜单栏面板换页时的尺寸和动效。用真的弹窗，屏幕亮着时会在菜单栏下面闪过几个色块。
set -euo pipefail
cd "$(dirname "$0")/.."
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aiusage-menu-panel.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

xcrun swiftc -parse-as-library -swift-version 5 -default-isolation MainActor \
  -target "$(uname -m)-apple-macos14.0" \
  AIUsage/Views/MenuBarPanel.swift scripts/MenuBarPanelRegression.swift -o "$WORK_DIR/regression"
"$WORK_DIR/regression"

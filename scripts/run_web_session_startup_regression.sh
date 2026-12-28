#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REGRESSION_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aiusage-web-session.XXXXXX")"
# WebKit 按程序名存放数据，用独有的名字，结束后连同数据一起删除。
NAME="aiusage-web-session-regression-$$"
trap 'rm -rf "$REGRESSION_DIR" "$HOME/Library/WebKit/$NAME" "$HOME/Library/Caches/$NAME" "$HOME/Library/HTTPStorages/$NAME"' EXIT

swift build --build-system native --package-path "$PROJECT_DIR/QuotaBackend" --target QuotaBackend >/dev/null
BACKEND_BIN="$(swift build --build-system native --package-path "$PROJECT_DIR/QuotaBackend" --show-bin-path)"
jq -r '.swiftCommands[] | select(.moduleName == "QuotaBackend") | .objects[]' \
  "$BACKEND_BIN/description.json" > "$REGRESSION_DIR/backend-objects.txt"

# 登录网址和界面写在同一个文件里，只取需要的那一段。
{
  echo "import Foundation"
  echo "import QuotaBackend"
  sed -n '/^enum ProviderLoginURLs {/,/^}/p' "$PROJECT_DIR/AIUsage/Views/WebLoginView.swift"
  echo 'extension String { var nilIfBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self } }'
} > "$REGRESSION_DIR/ProviderLoginURLs.swift"

swiftc -parse-as-library -swift-version 5 \
  -I "$BACKEND_BIN/Modules" -Xlinker -filelist -Xlinker "$REGRESSION_DIR/backend-objects.txt" \
  "${WEB_SESSION_KEEPER:-$PROJECT_DIR/AIUsage/Services/WebSessionKeeper.swift}" \
  "$REGRESSION_DIR/ProviderLoginURLs.swift" \
  "$PROJECT_DIR/scripts/WebSessionStartupRegression.swift" \
  -o "$REGRESSION_DIR/$NAME"

KEPT="$(uuidgen)"
UNUSED="$(uuidgen)"
"$REGRESSION_DIR/$NAME" prepare "$KEPT" "$UNUSED"
# 参数形式的设置只对这次运行有效，等于「以前用过网页登录」。
"$REGRESSION_DIR/$NAME" launch "$KEPT" "$UNUSED" -webSessions.used YES

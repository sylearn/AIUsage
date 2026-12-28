#!/usr/bin/env bash
# 真正启动打包好的应用，确认它能一直开着。其他检查都不经过启动流程，「一打开就闪退」只有这样才发现得了。
# 第一次是全新安装；第二次带着用过一段时间才有的状态，很多问题到这时才出现。
set -euo pipefail

# 会写入当前用户的设置和钥匙串，所以不能在平时用的 Mac 上运行。
if [[ "${GITHUB_ACTIONS:-}" != "true" ]]; then
  echo "This check changes the settings of the current user and only runs on GitHub Actions." >&2
  exit 2
fi

APP_PATH="${1:?usage: run_launch_check.sh <AIUsage.app> [seconds]}"
SECONDS_OPEN="${2:-20}"
DOMAIN="com.aiusage.desktop"
LOG="$(mktemp)"

launch() {
  local name="$1" pid
  "$APP_PATH/Contents/MacOS/AIUsage" > "$LOG" 2>&1 &
  pid=$!
  for ((i = 0; i < SECONDS_OPEN; i++)); do
    sleep 1
    if ! kill -0 "$pid" 2>/dev/null; then
      local status=0
      wait "$pid" || status=$?
      echo "FAIL: AIUsage quit by itself after about $((i + 1)) s ($name, status $status)"
      tail -20 "$LOG"
      exit 1
    fi
  done
  kill "$pid"
  wait "$pid" 2>/dev/null || true
  echo "PASS: AIUsage stayed open for $SECONDS_OPEN s ($name)"
}

launch "new installation"

# 用内置浏览器登录过 Grok Build。
defaults write "$DOMAIN" webSessions.used -bool true
# 自选过日期、固定和排序过账号，其中有的已经删掉。
defaults write "$DOMAIN" callAnalytics.period -string custom
defaults write "$DOMAIN" proxyStatsPeriod -string custom
defaults write "$DOMAIN" accountOrder -array gone gone
defaults write "$DOMAIN" accountGroupOrder -array gone codex
launch "used before"
launch "opened again"

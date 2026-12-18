#!/usr/bin/env bash
# Build gate: ArkTS compile + package (unsigned) + codelinter.
#
# Usage:
#   scripts/build-gate.sh          # full gate (i18n + build + lint + in-repo selftest)
#   scripts/build-gate.sh build    # hvigor assembleHap only
#   scripts/build-gate.sh lint     # codelinter only
#   scripts/build-gate.sh selftest # in-repo scripts/selftest only (no device/network)
#
# Environment (auto-detected, overridable):
#   HARMONY_CLT   command-line-tools root (default: $HOME/harmony-toolchain/command-line-tools)
#   JAVA_HOME     JDK (default: /opt/jdk21 or auto-detect under HARMONY_CLT parent)
#   AT_PRODUCT    build product (default: dev). The dev product uses signing
#                 material kept in-repo (agentteams-dev-signing/); the default
#                 product's signing config points at a developer host and
#                 fails to sign in CI-like containers.
set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# ── 红线闸：默认禁止 WebView/内嵌浏览器；例外需显式豁免标记 ──
# 口径：ArkWeb 是原生能力、本身不"臃肿"，但本 App 目前无任何需要套壳的场景；
# 新增 ArkWeb 必须在同文件写 `// @allow-arkweb: <一句话理由>` 才能过门。
no_webview_guard() {
  local hits files f bad=0
  hits="$(grep -rnE '\bWeb\(\{|\bWebviewController\b|@ohos\.web\.webview|@kit\.ArkWeb' \
            "$APP_DIR/entry/src/main/ets" --include='*.ets' 2>/dev/null || true)"
  [ -z "$hits" ] && return 0
  files="$(printf '%s\n' "$hits" | cut -d: -f1 | sort -u)"
  for f in $files; do
    if ! grep -q '@allow-arkweb:' "$f" 2>/dev/null; then
      echo "[gate] BLOCKED: ArkWeb/WebView without exemption in $f" >&2
      echo "        add '// @allow-arkweb: <reason>' or replace with native components" >&2
      bad=1
    fi
  done
  if [ "$bad" -ne 0 ]; then
    echo "$hits" >&2
    return 1
  fi
  echo "[gate] note: ArkWeb usage with explicit exemption accepted"
  return 0
}
no_webview_guard


CLT="${HARMONY_CLT:-$HOME/harmony-toolchain/command-line-tools}"
for cand in "/opt/harmony-toolchain/command-line-tools"; do
  if [ ! -d "$CLT" ] && [ -d "$cand" ]; then CLT="$cand"; break; fi
done
MODE="${1:-full}"

# hvigor/npm cache homes: ~/.hvigor and ~/.npm live outside the workspace and are
# read-only in a sandboxed session (bwrap mounts / read-only). Fall back to a
# workspace-local cache so the gate still runs; an explicit HVIGOR_USER_HOME or
# npm_config_cache always wins.
if [ -z "${HVIGOR_USER_HOME:-}" ] && [ ! -w "$HOME/.hvigor" ]; then
  WS_CACHE="$(cd "$APP_DIR/../.." && pwd)/.cache"
  mkdir -p "$WS_CACHE/hvigor-home" "$WS_CACHE/npm"
  # seed from the host cache once so hvigor does not try to npm-install pnpm
  if [ ! -d "$WS_CACHE/hvigor-home/wrapper" ] && [ -d "$HOME/.hvigor/wrapper" ]; then
    cp -a "$HOME/.hvigor/." "$WS_CACHE/hvigor-home/" 2>/dev/null || true
  fi
  export HVIGOR_USER_HOME="$WS_CACHE/hvigor-home"
  export npm_config_cache="${npm_config_cache:-$WS_CACHE/npm}"
  echo "[gate] ~/.hvigor not writable → HVIGOR_USER_HOME=$HVIGOR_USER_HOME"
fi

resolve_jdk() {
  if [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/java" ]; then return; fi
  for cand in /opt/jdk21 "$CLT/../../jdk21" "$HOME/harmony-toolchain/jdk21/jdk-21.0.12.1+1"; do
    if [ -x "$cand/bin/java" ]; then JAVA_HOME="$cand"; return; fi
  done
  # Container fallback: distro-packaged JDK under /usr/lib/jvm (hvigor and
  # codelinter run on 17+).
  for cand in /usr/lib/jvm/java-21-openjdk-amd64 /usr/lib/jvm/java-17-openjdk-amd64; do
    if [ -x "$cand/bin/java" ]; then JAVA_HOME="$cand"; return; fi
  done
  echo "error: JDK not found (set JAVA_HOME)" >&2; exit 3
}

run_build() {
  PRODUCT="${AT_PRODUCT:-dev}"
  echo "[gate] hvigor assembleHap (product=$PRODUCT) ..."
  ( cd "$APP_DIR" && env \
      DEVECO_SDK_HOME="$CLT/sdk" \
      JAVA_HOME="$JAVA_HOME" \
      PATH="$JAVA_HOME/bin:$CLT/tool/node/bin:$PATH" \
      "$CLT/tool/node/bin/node" "$CLT/hvigor/bin/hvigorw.js" assembleHap \
        --mode module -p 'module=entry@default' -p "product=$PRODUCT" \
        -p 'buildMode=debug' --no-daemon )
}

run_i18n() {
  echo "[gate] i18n parity check ..."
  local node_bin="node"
  [ -x "$CLT/tool/node/bin/node" ] && node_bin="$CLT/tool/node/bin/node"
  ( cd "$APP_DIR" && "$node_bin" scripts/i18n-check.mjs )
}

run_lint() {
  echo "[gate] codelinter ..."
  ( cd "$APP_DIR" && env \
      DEVECO_SDK_HOME="$CLT/sdk" \
      JAVA_HOME="$JAVA_HOME" \
      PATH="$JAVA_HOME/bin:$CLT/tool/node/bin:$PATH" \
      "$CLT/bin/codelinter" -c code-linter.json5 entry/src/main/ets )
}

run_selftest() {
  echo "[gate] in-repo selftest (scripts/selftest) ..."
  local node_bin="node"
  [ -x "$CLT/tool/node/bin/node" ] && node_bin="$CLT/tool/node/bin/node"
  ( cd "$APP_DIR" && "$node_bin" scripts/selftest/run.mjs )
}

if [ "$MODE" = "lint" ]; then resolve_jdk; run_lint; exit $?; fi
if [ "$MODE" = "selftest" ]; then run_selftest; exit $?; fi
resolve_jdk
if [ "$MODE" = "build" ]; then run_build; else run_i18n && run_build && run_lint && run_selftest; fi
echo "[gate] DONE"

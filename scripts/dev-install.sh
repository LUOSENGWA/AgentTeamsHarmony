#!/usr/bin/env bash
# 一键「构建 → 装机 → 校验」+ 分段计时
#
# 用法：
#   scripts/dev-install.sh                # 自动取 hdc list targets 首个在线设备
#   scripts/dev-install.sh <hdc-target>   # 指定设备（hdc -t 同格式）
#   AT_PRODUCT=dev scripts/dev-install.sh # 调试身份（bundleName
#                                         # io.agentscope.agentteams.hmosdev，须本机
#                                         # build-profile.json5 已配 dev product + profileDev.p7b）
#   默认 product = dev（调试身份直接装，本机 dev product + profileDev.p7b
#   已配好）；要装默认身份（io.agentscope.agentteams.hmos）显式 AT_PRODUCT=default。
#   AT_PRODUCT 只认 dev / default，其他值（含 typo 如 Dev）→
#   明确报错 + exit 2（不再静默落生产 bundle）；设备离线「只构建」→ exit 2；
#   版本校验失败 → exit 2。成功装完 = exit 0。
#
# 工具链：默认 $HOME/harmony-toolchain/command-line-tools，
# 可用环境变量 HARMONY_CLT 覆盖。JDK 与 scripts/build-gate.sh 同款探测
# （不再硬编码本机绝对路径），探测失败明确报错。
#
# 背景（安装耗时记录）：
#   设备侧「传输 0.6s + 安装 1.1s」本就不是瓶颈；感知慢的主体是
#   多轮命令往返与全量构建。本脚本把一轮迭代压成一条命令，
#   每段独立计时，慢在哪段一眼可见。设备离线时只构建不装机（快速失败）。
set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLT="${HARMONY_CLT:-$HOME/harmony-toolchain/command-line-tools}"
HDC=$CLT/sdk/default/openharmony/toolchains/hdc
PRODUCT="${AT_PRODUCT:-dev}"
# 只认 dev / default；其他任何值（含 typo 如 Dev）→ 明确报错 + exit 2
#（不再静默落 `*` 分支取生产 bundle）。
case "$PRODUCT" in
  dev) BUNDLE=io.agentscope.agentteams.hmosdev ;;
  default) BUNDLE=io.agentscope.agentteams.hmos ;;
  *)
    echo "[dev-install] ERROR: unknown AT_PRODUCT='$PRODUCT'（只认 dev / default，typo 不再静默落生产 bundle）" >&2
    exit 2
    ;;
esac
HAP=$APP_DIR/entry/build/$PRODUCT/outputs/default/entry-default-signed.hap

t0=$SECONDS
say() { printf '[dev-install] %s\n' "$*"; }

# JDK 探测（与 scripts/build-gate.sh resolve_jdk 同口径），替换原硬编码
# 本机绝对路径（.../jdk-21.0.12.1+1）；探测失败给明确报错（不再带病构建）。
resolve_jdk() {
  if [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/java" ]; then return; fi
  for cand in /opt/jdk21 "$CLT/../../jdk21" "$HOME/harmony-toolchain/jdk21/jdk-21.0.12.1+1"; do
    if [ -x "$cand/bin/java" ]; then JAVA_HOME="$cand"; return; fi
  done
  # Container fallback: distro-packaged JDK under /usr/lib/jvm (hvigor runs on 17+).
  for cand in /usr/lib/jvm/java-21-openjdk-amd64 /usr/lib/jvm/java-17-openjdk-amd64; do
    if [ -x "$cand/bin/java" ]; then JAVA_HOME="$cand"; return; fi
  done
  echo "[dev-install] ERROR: JDK not found (set JAVA_HOME)" >&2; exit 3
}
resolve_jdk

# hvigor/npm cache homes: ~/.hvigor and ~/.npm live outside the workspace and are
# read-only in a sandboxed session (bwrap mounts / read-only). Fall back to a
# workspace-local cache; an explicit HVIGOR_USER_HOME or npm_config_cache always wins
# （与 scripts/build-gate.sh 同口径）。
if [ -z "${HVIGOR_USER_HOME:-}" ] && [ ! -w "$HOME/.hvigor" ]; then
  WS_CACHE="$(cd "$APP_DIR/../.." && pwd)/.cache"
  mkdir -p "$WS_CACHE/hvigor-home" "$WS_CACHE/npm"
  if [ ! -d "$WS_CACHE/hvigor-home/wrapper" ] && [ -d "$HOME/.hvigor/wrapper" ]; then
    cp -a "$HOME/.hvigor/." "$WS_CACHE/hvigor-home/" 2>/dev/null || true
  fi
  export HVIGOR_USER_HOME="$WS_CACHE/hvigor-home"
  export npm_config_cache="${npm_config_cache:-$WS_CACHE/npm}"
  say "~/.hvigor not writable → HVIGOR_USER_HOME=$HVIGOR_USER_HOME"
fi

if [ -n "${1:-}" ]; then
  TGT=$1
else
  TGT=$("$HDC" list targets 2>/dev/null | grep -v '^\[' | head -1 || true)
  if [ -z "$TGT" ]; then
    echo "用法: $0 [hdc-target]（当前无在线设备，请显式指定目标）" >&2
    exit 2
  fi
  say "未指定目标，取首个在线设备: $TGT"
fi

build() {
  local rc=0
  ( cd "$APP_DIR" && env \
      PATH="$(dirname "$(dirname "$CLT")")/node24/bin:$JAVA_HOME/bin:/usr/bin:/bin" \
      JAVA_HOME="$JAVA_HOME" \
      DEVECO_SDK_HOME=$CLT/sdk \
      $CLT/tool/node/bin/node $CLT/hvigor/bin/hvigorw.js assembleHap \
        --mode module -p 'module=entry@default' -p "product=$PRODUCT" \
        -p 'buildMode=debug' --analyze=normal --parallel --no-daemon \
      > /tmp/dev-install-build.log 2>&1 ) || rc=$?
  if ! grep -q 'BUILD SUCCESSFUL' /tmp/dev-install-build.log; then
    say "构建失败（exit $rc），日志尾部："
    tail -20 /tmp/dev-install-build.log
    return 1
  fi
}

say "目标设备: $TGT"

# 0) 设备预检（离线快速失败，不挂在传输段）
# 离线「只构建」不再静默 exit 0 → 保留构建行为，但调用方可见失败（exit 2）
if ! timeout 5 "$HDC" -t "$TGT" shell "echo pong" 2>/dev/null | grep -q pong; then
  say "设备 $TGT 不可达（离线/未开无线调试）：只构建不装机。"
  if ! build; then
    say "构建失败且设备离线：「只构建」快速路径未完成（exit 1）"
    exit 1
  fi
  say "构建完成（未装机）: $(du -h "$HAP" | cut -f1)，设备恢复后重跑本脚本即可。"
  echo "[dev-install] ERROR: device offline — build only" >&2
  exit 2
fi

# 1) 增量构建（与构建门同款环境）
t1=$SECONDS
build
t2=$SECONDS
say "1/4 构建            : $((t2 - t1))s   (HAP $(du -h "$HAP" | cut -f1))"

# 2) 传输（60s 超时；无线链路抖动时快速失败）
t3=$SECONDS
timeout 60 "$HDC" -t "$TGT" file send "$HAP" /data/local/tmp/agentteams.hap > /dev/null || {
  say "传输失败/超时"; exit 1
}
t4=$SECONDS
say "2/4 传输            : $((t4 - t3))s"

# 3) 安装
t5=$SECONDS
timeout 120 "$HDC" -t "$TGT" shell bm install -p /data/local/tmp/agentteams.hap \
  | grep -q 'install bundle successfully' || {
  say "安装失败"; exit 1
}
t6=$SECONDS
say "3/4 设备安装        : $((t6 - t5))s"

# 4) 版本校验（以 applicationInfo 为准：dump 里模块级 versionName 是空串，
#    grep 首个命中会取到空值；首行 bundle 名须剥掉才能 json 解析）
# 版本解析失败不再静默 exit 0 → exit 2 + 明确报错
t7=$SECONDS
if ! VER=$("$HDC" -t "$TGT" shell bm dump -n "$BUNDLE" \
  | tail -n +2 \
  | python3 -c 'import json,sys; d=json.load(sys.stdin); ai=d["applicationInfo"]; print(ai["versionName"] + " / " + str(ai["versionCode"]))' 2>/dev/null); then
  echo "[dev-install] ERROR: version verification failed (bundle=$BUNDLE)" >&2
  exit 2
fi
t8=$SECONDS
say "4/4 版本校验        : $((t8 - t7))s   (versionName / versionCode = $VER)"
say "合计                : $((t8 - t0))s"

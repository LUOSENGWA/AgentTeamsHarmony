#!/usr/bin/env bash
# In-repo self-tests: pure Node 24, no network, no device.
# The same step is wired into scripts/build-gate.sh (full gate runs it after lint).
#   scripts/selftest.sh            # all suites
#   scripts/selftest.sh 01 03      # only suites whose filename starts with the prefixes
set -euo pipefail
APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$APP_DIR"
if [ -x "${HARMONY_CLT:-$HOME/harmony-toolchain/command-line-tools}/tool/node/bin/node" ]; then
  NODE_BIN="${HARMONY_CLT:-$HOME/harmony-toolchain/command-line-tools}/tool/node/bin/node"
else
  NODE_BIN="node"
fi
exec "$NODE_BIN" scripts/selftest/run.mjs "$@"

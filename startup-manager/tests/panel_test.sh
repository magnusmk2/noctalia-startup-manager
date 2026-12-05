#!/bin/sh
# Runs panel.luau against host stubs: builds one chunk from the harness, the
# desktop module (inlined in place of require), the panel and the test cases.
set -eu
dir=$(cd "$(dirname "$0")/.." && pwd)
out=$(mktemp --suffix=.luau)
trap 'rm -f "$out"' EXIT
{
  cat "$dir/tests/panel_harness.luau"
  echo 'local __desktop = (function()'
  grep -v '^--!strict' "$dir/desktop.luau"
  echo 'end)()'
  sed 's|^local D = require("./desktop.luau")|local D = __desktop|' "$dir/panel.luau"
  cat "$dir/tests/panel_cases.luau"
} > "$out"
luau "$out"

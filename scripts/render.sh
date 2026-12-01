#!/usr/bin/env bash
# Render tmux ANSI captures (*.ans) to PNG. Usage: render.sh <out-png-dir> <file.ans>...
# Each PNG is named <parent-dir>__<file>.png.
set -uo pipefail
OUT=$(mkdir -p "$1" && cd "$1" && pwd); shift
agent-browser --session render open about:blank >/dev/null 2>&1
agent-browser --session render set viewport 1500 900 2 >/dev/null 2>&1
for f in "$@"; do
  name="$(basename "$(cd "$(dirname "$f")" && pwd)")__$(basename "$f" .ans)"
  html="/tmp/render-$name.html"
  perl -pe 's/\e\]8;[^\e\a]*(\e\\|\a)//g' "$f" | uvx --quiet ansi2html > "$html"
  agent-browser --session render open "file://$html" >/dev/null 2>&1
  agent-browser --session render screenshot --full "$OUT/$name.png" >/dev/null 2>&1 && echo "$OUT/$name.png"
done
agent-browser --session render close >/dev/null 2>&1

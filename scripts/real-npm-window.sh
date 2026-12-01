#!/usr/bin/env bash
# A real `npm install -g` reinstall window, started by `actual update --auto`, with a hook firing
# every ~50 ms. actual: the published npm package (real launcher + platform package) in a user
# prefix, its platform binary replaced by the #985 release build (so `update --auto` exists).
# A local registry says latest is 0.19.0, so #985 runs the real
# `npm install -g --prefix <prefix> @actualai/actual@latest` (which reinstalls the published 0.18.0).
# Usage: real-npm-window.sh <label> <plugin-tree> <actual-985-binary> [platform]
set -uo pipefail
L="$1" SKILL=$(cd -- "$2" && pwd -P) BIN=$(readlink -f -- "$3") PLAT="${4:-linux-x64}"
E=$(cd -- "$(dirname -- "$0")" && pwd)
W=$E/out/npmwin-$L; rm -rf "$W"; mkdir -p "$W/home" "$W/repo/.actual/rules" "$W/log"
git -C "$W/repo" init -q; cp "$E/rule-v2.md" "$W/repo/.actual/rules/cross-cutting-persistence-abc123.md"
H=$W/home; P=$H/.npm-global
export HOME="$H" npm_config_cache="$W/npmcache"
npm install -g --prefix "$P" @actualai/actual@0.18.0 > "$W/log/npm-initial.txt" 2>&1; echo "initial npm install exit=$?"
PB=$(ls -d "$P"/lib/node_modules/@actualai/actual/node_modules/@actualai/actual-$PLAT/bin/actual 2>/dev/null || ls -d "$P"/lib/node_modules/@actualai/actual-$PLAT/bin/actual)
echo "platform binary: ${PB#$W/}"; echo "bin/actual -> $(readlink "$P/bin/actual")"
cp "$BIN" "$PB"
export PATH="$P/bin:$(dirname "$(command -v node)"):/usr/bin:/bin" ACTUAL_NO_TELEMETRY=1 ACTUAL_UPDATE_REGISTRY_URL=http://127.0.0.1:18784/tags ACTUAL_HOOK_CACHE_DIR="$W/hc"
unset CI ACTUAL_CONFIG_DIR ACTUAL_CONFIG ACTUAL_CLI_SUBPROCESS ACTUAL_NO_UPDATE_CHECK
echo "actual --version before: $(actual --version)"
prompt() { printf '{"session_id":"r","hook_event_name":"UserPromptSubmit","prompt":"hi","cwd":"%s"}' "$W/repo" \
  | (cd "$W/repo" && CLAUDE_PROJECT_DIR="$W/repo" "$SKILL/hooks/turn-start.sh" 2>/dev/null); }
classify() { case "$1" in
  *"updating right now"*) echo updating ;;
  *"can't find the actual CLI"*|*"Actual needs the actual CLI"*) echo MISSING-install-advice ;;
  *"installed but does not run"*) echo BROKEN-reinstall-advice ;;
  *'"decision":"block"'*) echo other-block ;;
  *) echo ok ;; esac; }
s=$(date +%s%N)
actual update --auto --agent claude > "$W/log/update.out" 2> "$W/log/update.err" &
UPD=$!
: > "$W/log/samples"
while kill -0 $UPD 2>/dev/null; do
  t=$(( ($(date +%s%N)-s)/1000000 ))
  have=$(command -v actual >/dev/null && echo on-path || echo NOT-on-path); out=$(prompt)
  echo "$t $have $(classify "$out") took=$(( ($(date +%s%N)-s)/1000000 - t ))ms" >> "$W/log/samples"
  sleep 0.05
done
wait $UPD; echo "update --auto exit=$? in $(( ($(date +%s%N)-s)/1000000 ))ms; stderr: $(tr '\n' ' ' < "$W/log/update.err" | cut -c1-300)"
echo "samples: $(wc -l < "$W/log/samples"); by result:"; awk '{print "  "$2, $3}' "$W/log/samples" | sort | uniq -c
echo "in-window samples (CLI not on PATH at hook start): $(awk '$2=="NOT-on-path"{print $1"ms:"$3":"$4}' "$W/log/samples" | tr '\n' ' ')"
echo "actual --version after: $(actual --version 2>&1)"

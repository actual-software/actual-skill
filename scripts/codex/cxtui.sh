#!/usr/bin/env bash
# Real interactive Codex (TUI in tmux) with the plugin installed the way #83 + #985 do it:
# `codex plugin add` (the manifest declares no hooks), then `actual plugin update` writes the
# user-level entries in $CODEX_HOME/hooks.json. Then one thread under the case's conditions.
# Usage: cxtui.sh <case>
#   current | missing | cli-0.7.0 | cli-unsupported | old-plugin-1.13.1 | gate-off | updating
# Saves <case>.start.ans/.txt and <case>.end.ans/.txt under out/cxtui/.
set -uo pipefail
CASE="$1"
E=$(cd -- "$(dirname -- "$0")" && pwd)
B985=$(readlink -f "$E/../../cli-985/target/release/actual")
SKILL=/home/user/workspace/repos/actual-skill
O=$E/out/cxtui; mkdir -p "$O"; W=$O/$CASE.d; rm -rf "$W"
H=$W/home; CH=$H/.codex; CFG=$H/.actualai/actual
mkdir -p "$CH" "$CFG" "$W/repo/.actual/rules" "$W/repo/src/persistence" "$W/bin" "$W/actualbin" "$W/src"
cp ~/.codex/auth.json "$CH/"; chmod 600 "$CH/auth.json"
printf '[projects."%s"]\ntrust_level = "trusted"\n' "$W/repo" > "$CH/config.toml"
cp "$E/../rule-v2.md" "$W/repo/.actual/rules/cross-cutting-persistence-abc123.md"
printf 'export const store = new Map<string, string>();\n' > "$W/repo/src/persistence/user_store.ts"
git -C "$W/repo" init -q; git -C "$W/repo" add -A
git -C "$W/repo" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm init
for t in node git; do ln -sf "$(command -v $t)" "$W/bin/$t"; done
ln -sf "$(command -v codex)" "$W/bin/codex"
ln -sf "$B985" "$W/actualbin/actual"
# Marketplace: a git copy of the plugin (#83's branch, or the real 1.13.1 for old-plugin).
if [ "$CASE" = old-plugin-1.13.1 ]; then
  git -C "$SKILL" archive 9f59f70 | tar -x -C "$W/src"
else
  git -C "$SKILL" archive HEAD | tar -x -C "$W/src"
fi
git -C "$W/src" init -q -b main; git -C "$W/src" add -A
git -C "$W/src" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm plugin
export HOME="$H" CODEX_HOME="$CH" ACTUAL_CONFIG_DIR="$CFG" ACTUAL_HOOK_CACHE_DIR="$W/hc" ACTUAL_NO_TELEMETRY=1 \
  ACTUAL_UPDATE_REGISTRY_URL=http://127.0.0.1:18783/tags
unset CI ACTUAL_CONFIG ACTUAL_CLI_SUBPROCESS ACTUAL_NO_UPDATE_CHECK
SETUP_PATH="$W/actualbin:$W/bin:/usr/bin:/bin"
PATH=$SETUP_PATH codex plugin marketplace add "$W/src" > "$W/setup.log" 2>&1
PATH=$SETUP_PATH codex plugin add actual-cli@actual-cli-skills >> "$W/setup.log" 2>&1
if [ "$CASE" != old-plugin-1.13.1 ]; then
  PATH=$SETUP_PATH actual plugin update >> "$W/setup.log" 2>&1; echo "actual plugin update exit=$?"
fi
echo "plugin cache: $(ls "$CH/plugins/cache/actual-cli-skills/actual-cli" | tr '\n' ' ')"
echo "user hooks.json events: $(jq -c '.hooks | keys' "$CH/hooks.json" 2>/dev/null || echo none)"
# The case's session environment.
SESS_PATH="$W/actualbin:$W/bin:/usr/bin:/bin"; EXTRA=""; HOLDER=""
case "$CASE" in
  current|old-plugin-1.13.1) ;;
  plugin-refused) # the installed copy claims 1.13.0, below the CLI's MIN_PLUGIN_VERSION 1.13.2
    for f in "$CFG"/codex-plugin/current/.codex-plugin/plugin.json "$CFG"/codex-plugin/current/.claude-plugin/plugin.json; do
      jq '.version="1.13.0"' "$f" > "$f.t" && mv "$f.t" "$f"; done ;;
  missing) SESS_PATH="$W/bin:/usr/bin:/bin" ;;
  cli-0.7.0) SESS_PATH="$E/../clis/0.7.0/bin:$W/bin:/usr/bin:/bin" ;;
  cli-unsupported) EXTRA="ACTUAL_UPDATE_REGISTRY_URL=http://127.0.0.1:18785/tags" ; rm -f "$CFG/update-check.yaml" ;;
  gate-off) SESS_PATH="$W/bin:/usr/bin:/bin"; EXTRA="ACTUAL_PLAN_GATE=off" ;;
  updating)
    SESS_PATH="$W/bin:/usr/bin:/bin"; : > "$CFG/self-update.lock"
    perl -MFcntl=:flock -e 'open(my $f, ">>", $ARGV[0]) or die; flock($f, LOCK_EX) or die; sleep 600' "$CFG/self-update.lock" & HOLDER=$! ;;
esac
echo "session: PATH=${SESS_PATH//$W/<run>} ${EXTRA}; actual on PATH: $(PATH=$SESS_PATH command -v actual >/dev/null && PATH=$SESS_PATH actual --version || echo none)"
T="tmux -L cxtui-$CASE"
trap '$T kill-server 2>/dev/null; [ -n "$HOLDER" ] && kill $HOLDER 2>/dev/null; for p in $(ps -eo pid,args | awk -v h="$CH/packages" "index(\$0,h) && /app-server-daemon/ {print \$1}"); do kill $p 2>/dev/null; done' EXIT
$T kill-server 2>/dev/null
$T new-session -d -s s -x 160 -y 46 -c "$W/repo" "env HOME=$H CODEX_HOME=$CH ACTUAL_CONFIG_DIR=$CFG ACTUAL_HOOK_CACHE_DIR=$W/hc ACTUAL_NO_TELEMETRY=1 ACTUAL_UPDATE_REGISTRY_URL=$ACTUAL_UPDATE_REGISTRY_URL $EXTRA PATH=$SESS_PATH codex --dangerously-bypass-hook-trust; sleep 900"
snap() { $T capture-pane -e -p -t s > "$O/$CASE.$1.ans"; $T capture-pane -p -t s > "$O/$CASE.$1.txt"; }
sleep 14; snap start
$T send-keys -t s -l 'Run: cat src/persistence/user_store.ts  then reply with exactly: done'; sleep 1; $T send-keys -t s Enter
for _ in $(seq 1 25); do sleep 3; $T capture-pane -p -t s | grep -q -E '• done|Blocked by hook|Worked for' && break; done; sleep 5
snap end
echo "--- end screen"; grep -v '^\s*$' "$O/$CASE.end.txt" | sed -n '3,20p' | cut -c1-220

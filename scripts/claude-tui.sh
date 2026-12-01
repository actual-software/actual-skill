#!/usr/bin/env bash
# Interactive Claude Code (TUI in tmux) with the plugin from a tree.
# Usage: claude-tui.sh <label> <plugin-tree> <normal|missing|updating> [actual-binary]
# Saves ANSI screen captures as <label>-<step>.ans and plain text as .txt under out/tui-<label>/.
set -uo pipefail
L="$1" SKILL=$(cd -- "$2" && pwd -P) MODE="$3" BIN="${4:-}"; [ -n "$BIN" ] && BIN=$(readlink -f -- "$BIN")
E=$(cd -- "$(dirname -- "$0")" && pwd)
W=$E/out/tui-$L; rm -rf "$W"; mkdir -p "$W/cfg" "$W/home" "$W/repo/.actual/rules" "$W/repo/src/persistence" "$W/bin" "$W/actualcfg"
git -C "$W/repo" init -q; cp "$E/rule-v2.md" "$W/repo/.actual/rules/cross-cutting-persistence-abc123.md"
printf 'export const store = new Map<string, string>();\n' > "$W/repo/src/persistence/user_store.ts"
for t in node git; do ln -sf "$(command -v $t)" "$W/bin/$t"; done
[ "$MODE" = normal ] && ln -sf "$BIN" "$W/bin/actual"
cat > "$W/cfg/.claude.json" <<EOF
{"hasCompletedOnboarding": true, "theme": "dark", "projects": {"$W/repo": {"hasTrustDialogAccepted": true, "hasCompletedProjectOnboarding": true}}}
EOF
HOLDER=""
if [ "$MODE" = updating ]; then
  : > "$W/actualcfg/self-update.lock"
  perl -MFcntl=:flock -e 'open(my $f, ">>", $ARGV[0]) or die; flock($f, LOCK_EX) or die; sleep 600' "$W/actualcfg/self-update.lock" & HOLDER=$!
fi
T="tmux -L tui-$L"
trap '$T kill-server 2>/dev/null; [ -n "$HOLDER" ] && kill $HOLDER 2>/dev/null' EXIT
$T kill-server 2>/dev/null
$T new-session -d -s s -x 150 -y 42 -c "$W/repo" "env HOME=$W/home CLAUDE_CONFIG_DIR=$W/cfg CLAUDE_CODE_OAUTH_TOKEN=\$CLAUDE_CODE_OAUTH_TOKEN PATH=$W/bin:/usr/bin:/bin ACTUAL_CONFIG_DIR=$W/actualcfg ACTUAL_HOOK_CACHE_DIR=$W/hc ACTUAL_NO_TELEMETRY=1 ACTUAL_UPDATE_REGISTRY_URL=http://127.0.0.1:18783/tags $(command -v claude) --plugin-dir $SKILL; sleep 900"
snap() { $T capture-pane -e -p -t s > "$W/$1.ans"; $T capture-pane -p -t s > "$W/$1.txt"; }
for i in 1 2 3 4 5 6 7 8; do sleep 0.5; snap "start-$i"; done
sleep 6; snap ready
$T send-keys -t s -l 'Read src/persistence/user_store.ts and tell me which architecture rule id you were given, if any.'; sleep 0.5; $T send-keys -t s Enter
for i in $(seq 1 30); do sleep 2; snap answer; grep -q -E 'R-001|rule|blocked|updating|PATH' "$W/answer.txt" && [ $i -gt 4 ] && break; done
sleep 4; snap answer
echo "status line seen during start: $(grep -l 'Getting Actual ready' "$W"/start-*.txt 2>/dev/null | wc -l) of 8 captures"
grep -v '^\s*$' "$W/answer.txt" | tail -25

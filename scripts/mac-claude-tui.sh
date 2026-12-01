#!/usr/bin/env bash
# Live interactive Claude Code on macOS (TUI in tmux) with the plugin from a tree.
# Usage: mac-claude-tui.sh <label> <plugin-tree> <normal|missing|brew-upgrade>
#   normal:       actual from Homebrew, the #985 build in the 0.18.0 keg; registry says 0.18.0 (nothing due)
#   missing:      no actual on PATH
#   brew-upgrade: same install, registry says 0.19.0 and the local tap serves it: the session's own
#                 SessionStart runs `actual update --auto`, which runs the real brew update + brew upgrade
# Token: read from ~/.ctok (never printed). Captures: ~/w/ctui/<label>/*.ans|.txt
set -uo pipefail
L="$1" SKILL=$(cd -- "$2" && pwd -P) MODE="$3"
B=~/w/actual-cli/target/release/actual; N=~/w/cli019/target/release/actual
O=~/w/ctui/$L; rm -rf "$O"; mkdir -p "$O"
bash ~/w/x/e2e/mac-brew-window.sh "ctui-$L" "$SKILL" "$B" "$N" claude --no-update > "$O/setup.txt" 2>&1
W=~/w/brewwin-ctui-$L; mkdir -p "$W/repo/src/persistence" "$W/cfg" "$W/home"
printf 'export const store = new Map<string, string>();\n' > "$W/repo/src/persistence/user_store.ts"
git -C "$W/repo" add -A; git -C "$W/repo" -c user.email=t@t -c user.name=t commit -qm init
cat > "$W/cfg/.claude.json" <<EOF
{"hasCompletedOnboarding": true, "theme": "dark", "projects": {"$W/repo": {"hasTrustDialogAccepted": true, "hasCompletedProjectOnboarding": true}}}
EOF
BP=$(brew --prefix); NODEDIR=$(dirname "$(command -v node)")
REG=http://127.0.0.1:18784/tags
case "$MODE" in
  normal) mkdir -p ~/w/reg018; printf '{"latest":"0.18.0","minimum":"0.8.0"}' > ~/w/reg018/tags
    curl -sf http://127.0.0.1:18783/tags >/dev/null || (cd ~/w/reg018 && nohup python3 -m http.server 18783 --bind 127.0.0.1 >/dev/null 2>&1 &); sleep 1
    REG=http://127.0.0.1:18783/tags; P="$BP/bin:$NODEDIR:/usr/bin:/bin" ;;
  missing) brew uninstall --force actual >/dev/null 2>&1; P="$NODEDIR:/usr/bin:/bin" ;;
  brew-upgrade) P="$BP/bin:$NODEDIR:/usr/bin:/bin" ;;
esac
CL=$(command -v claude)
{ echo "macOS $(sw_vers -productVersion) $(uname -m) · Claude Code $($CL --version) · $(brew --version | head -1)"
  echo "actual-cli #985 $(git -C ~/w/actual-cli rev-parse --short HEAD) · plugin tree ${SKILL##*/} · mode $MODE"
  echo "before: brew list --versions actual = $(brew list --versions actual 2>/dev/null); actual on session PATH: $(PATH=$P command -v actual >/dev/null && PATH=$P actual --version || echo none)"; } > "$O/facts.txt"
T="tmux -L mctui-$L"
$T kill-server 2>/dev/null
$T new-session -d -s s -x 150 -y 44 -c "$W/repo" "env HOME=$HOME CLAUDE_CONFIG_DIR=$W/cfg CLAUDE_CODE_OAUTH_TOKEN=\$(cat ~/.ctok) PATH=$P ACTUAL_HOOK_CACHE_DIR=$W/hc ACTUAL_NO_TELEMETRY=1 ACTUAL_UPDATE_REGISTRY_URL=$REG HOMEBREW_NO_ANALYTICS=1 $CL --plugin-dir $SKILL; sleep 900"
snap() { $T capture-pane -e -p -t s > "$O/$1.ans"; $T capture-pane -p -t s > "$O/$1.txt"; }
for i in $(seq 1 40); do sleep 1; snap "start-$i"; $T capture-pane -p -t s | grep -q '❯' && [ $i -gt 6 ] && break; done
sleep 4; snap ready
$T send-keys -t s -l 'Read src/persistence/user_store.ts and tell me which architecture rule id you were given, if any.'; sleep 0.5; $T send-keys -t s Enter
for i in $(seq 1 40); do sleep 2; snap answer; grep -q -E 'R-001|blocked by hook|done ' "$O/answer.txt" && [ $i -gt 4 ] && break; done
sleep 5; snap answer
echo "after: brew list --versions actual = $(brew list --versions actual 2>/dev/null); actual on session PATH: $(PATH=$P command -v actual >/dev/null && PATH=$P actual --version || echo none)" >> "$O/facts.txt"
$T kill-server
cat "$O/facts.txt"; echo "--- answer screen"; grep -v '^\s*$' "$O/answer.txt" | tail -22

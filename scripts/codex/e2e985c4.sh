#!/usr/bin/env bash
# Codex end-to-end for actual-skill#83 + actual-cli#985 (real Codex, real #985 release build).
# Usage: e2e985.sh <case> <port>   cases: fresh | migrate
#   fresh:   install the plugin (2.0.0) from a git marketplace, `actual plugin update`, trust once;
#            then: no-op cost, two plugin releases (2.0.1, 2.0.2) with no re-trust, CLI behind
#            (fast and slow npm), offline, CI, read-only npm prefix, uninstall.
#   migrate: plugin 1.15.0 (origin/main, bundled hooks) installed and trusted; publish 2.0.0;
#            the old bundled hooks' session-start brief starts the update; next thread trusts the
#            user entries once; no double run.
set -uo pipefail
CASE="$1" PORT="$2"
E=$(cd -- "$(dirname -- "$0")" && pwd)
REAL985=$E/../../cli-985/target/release/actual
SKILL=/home/user/workspace/repos/actual-skill
W=$E/out/e2e-$CASE; rm -rf "$W"; mkdir -p "$W"
H=$W/home; mkdir -p "$H/.codex" "$W/repo/.actual/rules" "$W/bin" "$W/logbin" "$W/log" "$W/srv"
T="tmux -L e2e-$CASE"; PIDS=()
trap '$T kill-server 2>/dev/null; for p in "${PIDS[@]}"; do kill $p 2>/dev/null; done' EXIT
cp ~/.codex/auth.json "$H/.codex/"; chmod 600 "$H/.codex/auth.json"
printf '[projects."%s"]\ntrust_level = "trusted"\n' "$W/repo" > "$H/.codex/config.toml"
git -C "$W/repo" init -q; cp "$E/../rule-v2.md" "$W/repo/.actual/rules/cross-cutting-persistence-abc123.md"
mkdir -p "$W/repo/src/persistence"; printf 'export const store = new Map<string, string>();\n' > "$W/repo/src/persistence/user_store.ts"
for t in node git python3; do ln -sf "$(command -v $t)" "$W/bin/$t"; done
REALCODEX=$(readlink -f "$(command -v codex)")
# codex shim: logs what actual asks of Codex (plugin commands), optional delay on upgrade.
cat > "$W/bin/codex" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = plugin ] && echo "\$(date +%T) codex \$*" >> $W/log/agent
if [ "\${1:-} \${2:-} \${3:-}" = "plugin marketplace upgrade" ] && [ -f $W/slow-codex ]; then sleep \$(cat $W/slow-codex); fi
exec "$(command -v codex)" "\$@"
EOF
chmod +x "$W/bin/codex"

# actual as an npm global install: <prefix>/lib/node_modules/@actualai/actual/node_modules/@actualai/actual-linux-x64/bin/actual
P=$H/.npm-global; EXE=$P/lib/node_modules/@actualai/actual/node_modules/@actualai/actual-linux-x64/bin/actual
mkdir -p "$(dirname "$EXE")" "$P/bin"; cp "$REAL985" "$EXE"; ln -s "$EXE" "$P/bin/actual"
cp "$REAL985" "$W/actual-0.18-real"
# fake npm: logs, waits $W/slow-npm seconds, then "installs 0.19.0" (a wrapper that reports 0.19.0).
cat > "$W/bin/npm" <<EOF
#!/usr/bin/env bash
echo "\$(date +%T) npm \$*" >> $W/log/npm
[ -f $W/slow-npm ] && sleep \$(cat $W/slow-npm)
printf '#!/usr/bin/env bash\n[ "\$1" = --version ] && { echo "actual 0.19.0"; exit 0; }\nexec $W/actual-0.18-real "\$@"\n' > "$EXE.new"
chmod +x "$EXE.new"; mv -f "$EXE.new" "$EXE"; echo "added 1 package"
EOF
chmod +x "$W/bin/npm"
# logging shim first on PATH; execs the npm-layout binary through <prefix>/bin/actual.
cat > "$W/logbin/actual" <<EOF
#!/usr/bin/env bash
echo "\$(date +%T.%3N) v=\${ACTUAL_PLUGIN_VERSION:--} host=\${ACTUAL_HOOK_HOST:--} \$* reg=\${ACTUAL_UPDATE_REGISTRY_URL:-unset}" >> $W/log/cli
exec $P/bin/actual "\$@"
EOF
chmod +x "$W/logbin/actual"
REG=http://127.0.0.1:18783/tags   # latest 0.18.0 (= this build): no CLI upgrade due
export HOME="$H" CODEX_HOME="$H/.codex" ACTUAL_NO_TELEMETRY=1 ACTUAL_UPDATE_REGISTRY_URL="$REG" \
  PATH="$W/logbin:$W/bin:$P/bin:/usr/bin:/bin"
unset CI ACTUAL_CONFIG_DIR ACTUAL_CONFIG ACTUAL_CLI_SUBPROCESS ACTUAL_NO_UPDATE_CHECK
CFG=$H/.actualai/actual

# The marketplace: this tree (working copy), versions set per release.
SRC=$W/src
setv() { # $1 version, $2 optional "base" ref to start from
  for f in "$SRC/.claude-plugin/plugin.json" "$SRC/.codex-plugin/plugin.json"; do
    jq --arg v "$1" '.version=$v' "$f" > "$f.t" && mv "$f.t" "$f"; done
  echo "# release $1" >> "$SRC/hooks/preflight.sh"
  git -C "$SRC" add -A; git -C "$SRC" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm "v$1"
}
publish() { git -C "$SRC" push -q -f "$W/srv/actual-skill.git" HEAD:main; }
if [ "$CASE" = migrate ] || [ "$CASE" = midswap ]; then
  git clone -q "$SKILL" "$SRC"; git -C "$SRC" fetch -q "$SKILL" 0726b2546ae338877e119339410fbf71d01acfba; git -C "$SRC" checkout -q -B main FETCH_HEAD   # 1.15.0 (origin/main), bundled hooks
else
  cp -R "$SKILL" "$SRC"; git -C "$SRC" checkout -q -B main; git -C "$SRC" add -A
  git -C "$SRC" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm wip --allow-empty
  setv 2.0.0
fi
git clone -q --bare "$SRC" "$W/srv/actual-skill.git"; git -C "$W/srv/actual-skill.git" symbolic-ref HEAD refs/heads/main
python3 "$E/../git-smart-http.py" "$W/srv" "$PORT" >/dev/null 2>&1 & PIDS+=($!); sleep 1
codex plugin marketplace add "http://127.0.0.1:$PORT/actual-skill.git" >/dev/null 2>&1
codex plugin add actual-cli@actual-cli-skills >/dev/null 2>&1
: > "$W/log/agent"

# The user's own hooks, which must stay where they are.
OWN="echo own-\$(date +%s) >> $W/log/own"
jq -n --arg c "$OWN" '{hooks:{SessionStart:[{matcher:"startup",hooks:[{type:"command",command:$c,timeout:5}]}],Stop:[{hooks:[{type:"command",command:$c,timeout:5}]}]}}' > "$H/.codex/hooks.json"

state() {
  echo "    installed cache: $(ls "$H/.codex/plugins/cache/actual-cli-skills/actual-cli" 2>/dev/null | tr '\n' ' ')"
  echo "    copies: $(ls "$CFG/codex-plugin" 2>/dev/null | tr '\n' ' ') current -> $(readlink "$CFG/codex-plugin/current" 2>/dev/null)"
  echo "    hooks.json: $(jq -c '[.hooks | to_entries[] | {(.key): [.value[] | [.hooks[].command | if test("codex-plugin/current") then (sub(".*/hooks/";"ours:")) elif test("own-") then "own" else . end]]}] | add' "$H/.codex/hooks.json" 2>/dev/null)"
}
thread() { # $1 label, $2 trust|look
  $T kill-server 2>/dev/null; : > "$W/log/cli"; : > "$W/log/own"; : > "$W/log/agent"
  $T new-session -d -s s -x 180 -y 50 -c "$W/repo" "env HOME=$H CODEX_HOME=$H/.codex PATH=$PATH ACTUAL_NO_TELEMETRY=1 ACTUAL_UPDATE_REGISTRY_URL=$ACTUAL_UPDATE_REGISTRY_URL $REALCODEX; sleep 900"
  local t0=$(date +%s) scr; sleep 12
  scr=$($T capture-pane -p -t s)
  $T capture-pane -e -p -t s > "$W/$1.start.ans"
  if printf '%s' "$scr" | grep -q 'Hooks need review'; then
    echo "  [$1] review prompt: YES ($(printf '%s' "$scr" | grep -o '[0-9]* hooks\? \(is\|are\) new or changed'))"
    if [ "${2:-look}" = trust ]; then sleep 2; $T send-keys -t s Down; sleep 1; $T capture-pane -p -t s | grep -q "› 2. Trust all" || echo "  [$1] WARN trust option not selected"; $T send-keys -t s Enter; else $T send-keys -t s Down; $T send-keys -t s Down; sleep 0.5; $T send-keys -t s Enter; fi
    sleep 3
  else echo "  [$1] review prompt: no"; fi
  $T send-keys -t s -l 'Run: cat src/persistence/user_store.ts  then reply with exactly: done'; sleep 1; $T send-keys -t s Enter
  for _ in $(seq 1 30); do sleep 3; $T capture-pane -p -t s | grep -q '^• done\|^  done$\|• done' && break; done; sleep 6
  $T capture-pane -p -S -200 -t s > "$W/$1.screen.txt"; $T capture-pane -e -p -t s > "$W/$1.end.ans"
  echo "  [$1] CLI calls by plugin version: $(awk '$2!="v=-"||1{print $2}' "$W/log/cli" | sort | uniq -c | tr -s ' ' | tr '\n' ';')"
  echo "  [$1] preflight update calls: $(grep -c 'update --auto' "$W/log/cli"); session-start briefs: $(grep -c 'codex-session-start' "$W/log/cli"); impl-check: $(grep -c 'impl-check' "$W/log/cli"); own hook runs: $(wc -l < "$W/log/own")"
  echo "  [$1] codex plugin commands actual ran: $(cut -d' ' -f2- "$W/log/agent" | tr '\n' '|')"
  local up; up=$(grep -m1 'marketplace upgrade' "$W/log/agent" | cut -d' ' -f1)
  [ -n "$up" ] && echo "  [$1] plugin upgrade ran at $up; hook CLI calls after it: $(awk -v t="$up" 'substr($1,1,8)>t' "$W/log/cli" | wc -l) [$(awk -v t="$up" 'substr($1,1,8)>t {print $2, $4}' "$W/log/cli" | sort | uniq -c | tr -s ' ' | tr '\n' ';')]"
  echo "  [$1] hook errors on screen: $(grep -c -i 'hook failed\|No such file\|approval required' "$W/$1.screen.txt")"
}
age_stamp() { rm -f "$CFG/plugin-update-codex.stamp"; }   # as if a day passed for the plugin step
timed() { local s=$(date +%s%N); "$@"; echo "$(( ($(date +%s%N)-s)/1000000 ))ms"; }

if [ "$CASE" = fresh ]; then
  echo "== C1 fresh install: codex plugin add (2.0.0), then actual plugin update"
  state
  actual plugin update > "$W/pu.out" 2> "$W/pu.err"; echo "  actual plugin update exit=$? out=[$(tr '\n' ' ' < "$W/pu.out")] err=[$(tr '\n' ' ' < "$W/pu.err" | cut -c1-200)]"
  state
  thread t1 trust
  echo "== C2 no change: next thread"
  thread t2 look
  echo "  no-op update --auto --agent codex --budget 20 (x3): $(for i in 1 2 3; do timed actual update --auto --agent codex --budget 20 2>/dev/null; done | tr '\n' ' ')"
  echo "  hooks.json mtime unchanged by no-op: $(stat -c %Y "$H/.codex/hooks.json") (before t2 the same? see state)"
  for v in 2.0.1 2.0.2; do
    echo "== C3 plugin release $v (a day later)"
    setv $v; publish; age_stamp
    thread "t-$v-a" look; state
    thread "t-$v-b" look
  done
  echo "== C4 CLI behind (registry latest 0.19.0), npm takes 3 s"
  export ACTUAL_UPDATE_REGISTRY_URL=http://127.0.0.1:18784/tags; rm -f "$CFG/update-check.yaml"; echo 3 > "$W/slow-npm"
  thread t-cli look
  echo "    npm log: $(cat "$W/log/npm" 2>/dev/null | tr '\n' '|'); actual --version now: $(actual --version)"
  echo "    registry override seen by hook calls: $(grep -o 'reg=[^ ]*' "$W/log/cli" | sort | uniq -c | tr '\n' ';')"
  echo "== C5 CLI behind, npm takes 60 s (over the budget): preflight timing"
  cp "$W/actual-0.18-real" "$EXE"; rm -f "$CFG"/cli-*.stamp "$CFG/update-check.yaml"; : > "$W/log/npm"; echo 60 > "$W/slow-npm"
  CUR=$CFG/codex-plugin/current
  env_preflight() { printf '{"session_id":"p","hook_event_name":"SessionStart","source":"startup","cwd":"%s"}' "$W/repo" | (cd "$W/repo" && ACTUAL_HOOK_HOST=codex "$CUR/hooks/preflight.sh"); }
  s=$(date +%s); env_preflight > "$W/c5.out"; echo "  preflight returned in $(( $(date +%s)-s ))s, output: $(head -c 160 "$W/c5.out")"
  sleep 2; echo "  npm started: $(wc -l < "$W/log/npm"), update worker still running: $(pgrep -f 'actual update --auto' >/dev/null && echo yes || echo no)"
  sleep 62; echo "  after it finished: actual --version = $(actual --version)"
  rm -f "$W/slow-npm"; cp "$W/actual-0.18-real" "$EXE"
  echo "== C6 offline registry, no cache: preflight timing"
  export ACTUAL_UPDATE_REGISTRY_URL=http://127.0.0.1:9/tags; rm -f "$CFG/update-check.yaml" "$CFG"/cli-*.stamp; age_stamp
  s=$(date +%s); env_preflight > /dev/null; echo "  first: $(( $(date +%s)-s ))s"
  s=$(date +%s); env_preflight > /dev/null; echo "  second (failed attempt counts): $(( $(date +%s)-s ))s"
  echo "== C7 refusals"
  echo "  CI=1: $(CI=1 actual update --auto --agent codex 2>&1 | head -1)"
  echo "  ACTUAL_NO_UPDATE_CHECK=1: $(ACTUAL_NO_UPDATE_CHECK=1 actual update --auto --agent codex 2>&1 | head -1)"
  echo "  read-only npm prefix, CLI behind:"
  export ACTUAL_UPDATE_REGISTRY_URL=http://127.0.0.1:18784/tags; rm -f "$CFG/update-check.yaml" "$CFG"/cli-*.stamp; : > "$W/log/npm"
  chmod a-w "$P/lib/node_modules/@actualai" "$P/bin"
  echo "    $(actual update --auto --agent codex 2>&1 | head -2 | tr '\n' ' ')  npm runs: $(wc -l < "$W/log/npm")"
  chmod u+w "$P/lib/node_modules/@actualai" "$P/bin"
  export ACTUAL_UPDATE_REGISTRY_URL=$REG
  echo "== C8 uninstall"
  codex plugin remove actual-cli@actual-cli-skills >/dev/null 2>&1; echo "  codex plugin remove exit=$?"
  thread t-removed-1 look; state
  thread t-removed-2 look; state
fi

if [ "$CASE" = cli ]; then
  echo "== C1' install + actual plugin update + trusted first thread (registry latest 0.18.0)"
  actual plugin update >/dev/null 2>&1; thread c1 trust
  echo "== C4 CLI behind in a real Codex session: registry latest 0.19.0, npm takes 3 s"
  $T kill-server 2>/dev/null
  for p in $(ps -eo pid,args | awk -v h="$H/.codex/packages" 'index($0,h) && /app-server-daemon/ {print $1}'); do kill $p; done; sleep 2
  echo "    codex daemons for this home after restart: $(ps -eo args | grep -c "[e]2e-cli/home/.codex/packages")"
  export ACTUAL_UPDATE_REGISTRY_URL=http://127.0.0.1:18784/tags; rm -f "$CFG/update-check.yaml"; echo 3 > "$W/slow-npm"
  echo "    actual --version before: $(actual --version)"
  thread t-cli look
  echo "    npm log: $(cat "$W/log/npm" 2>/dev/null | tr '\n' '|'); actual --version now: $(actual --version)"
  echo "    registry seen by hook calls: $(grep -o 'reg=[^ ]*' "$W/log/cli" | sort | uniq -c | tr '\n' ';')"
  echo "    preflight update call: $(grep 'update --auto' "$W/log/cli" | head -2 | tr '\n' '|')"
  echo "== C4b next thread on the upgraded CLI"
  thread t-cli-next look
  echo "    actual --version: $(actual --version); npm runs this thread: $(wc -l < "$W/log/npm") total"
fi

if [ "$CASE" = midswap ]; then
  echo "== X0 one Codex thread on plugin 1.15.0 (bundled hooks), trusted; turn 1"
  $T kill-server 2>/dev/null; : > "$W/log/cli"; : > "$W/log/agent"
  $T new-session -d -s s -x 180 -y 50 -c "$W/repo" "env HOME=$H CODEX_HOME=$H/.codex PATH=$PATH ACTUAL_NO_TELEMETRY=1 ACTUAL_UPDATE_REGISTRY_URL=$ACTUAL_UPDATE_REGISTRY_URL $REALCODEX; sleep 900"
  sleep 12; $T capture-pane -e -p -t s > "$W/x.start.ans"
  if $T capture-pane -p -t s | grep -q 'Hooks need review'; then echo "  review prompt at start: YES"; sleep 2; $T send-keys -t s Down; sleep 1; $T send-keys -t s Enter; sleep 4; fi
  turn() { $T send-keys -t s -l "Run: cat src/persistence/user_store.ts  then reply with exactly: $1"; sleep 1; $T send-keys -t s Enter
    for _ in $(seq 1 30); do sleep 3; $T capture-pane -p -t s | grep -q "• $1" && break; done; sleep 8; }
  turn one
  $T capture-pane -e -p -t s > "$W/x.turn1.ans"
  n1=$(wc -l < "$W/log/cli"); echo "  turn 1 hook CLI calls: $n1 [$(awk '{print $2, $4}' "$W/log/cli" | sort | uniq -c | tr -s ' ' | tr '\n' ';')]"
  echo "== X1 publish 2.0.0 and run actual plugin update in another terminal while the thread stays open"
  git -C "$SRC" fetch -q "$SKILL" HEAD && git -C "$SRC" reset -q --hard FETCH_HEAD
  setv 2.0.0; publish; age_stamp
  actual plugin update > "$W/pu.out" 2> "$W/pu.err"; echo "  actual plugin update exit=$? stdout=[$(tr '\n' ' ' < "$W/pu.out")]"
  for d in "$H/.codex/plugins/cache/actual-cli-skills/actual-cli/"*; do echo "  cache entry ${d##*/}: $( [ -L "$d" ] && echo "symlink -> $(readlink "$d")" || echo "real directory")$( [ -e "$d/.actual-bridge" ] && echo ", has .actual-bridge marker")$( [ -f "$d/.codex-plugin/plugin.json" ] && echo ", manifest version $(jq -r .version "$d/.codex-plugin/plugin.json"), manifest hooks: $(jq -c .hooks "$d/.codex-plugin/plugin.json")")"; done
  echo "== X2 turn 2 in the same thread, after the swap"
  turn two
  $T capture-pane -e -p -t s > "$W/x.turn2.ans"; $T capture-pane -p -S -300 -t s > "$W/x.screen.txt"
  echo "  turn 2 hook CLI calls: $(( $(wc -l < "$W/log/cli") - n1 )) [$(tail -n +$((n1+1)) "$W/log/cli" | awk '{print $2, $4}' | sort | uniq -c | tr -s ' ' | tr '\n' ';')]"
  echo "  hook errors on screen (whole thread): $(grep -c -i 'hook failed\|No such file\|not a directory' "$W/x.screen.txt")"
  echo "  Actual hook lines on screen: $(grep -c 'Hook · Actual' "$W/x.screen.txt")"
fi

if [ "$CASE" = migrate ]; then
  echo "== M0 plugin 1.15.0 with bundled hooks, trusted"
  state
  thread m0 trust
  echo "== M1 publish 2.0.0 (this tree, no bundled hooks); a thread on the old hooks"
  git -C "$SRC" fetch -q "$SKILL" HEAD && git -C "$SRC" reset -q --hard FETCH_HEAD
  cp -R "$SKILL/CONTRIBUTING.md" "$SRC/" ; setv 2.0.0; publish; age_stamp
  thread m1 look; sleep 25; state
  for d in "$H/.codex/plugins/cache/actual-cli-skills/actual-cli/"*; do echo "  cache entry ${d##*/}: $( [ -L "$d" ] && echo "symlink -> $(readlink "$d")" || echo "real directory")$( [ -e "$d/.actual-bridge" ] && echo ", has .actual-bridge marker")"; done
  echo "  old cache path now: $(ls -la "$H/.codex/plugins/cache/actual-cli-skills/actual-cli/" | grep -v total | awk '{print $9,$10,$11}' | tr '\n' ';')"
  echo "== M2 next thread"
  thread m2 trust; state
  echo "== M3 the thread after"
  thread m3 look
fi

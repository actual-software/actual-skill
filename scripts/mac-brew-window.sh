#!/usr/bin/env bash
# A real Homebrew upgrade window on macOS, started by `actual update --auto` (#985), while a plugin
# hook fires every ~50 ms.
# - `brew install actual-software/actual/actual` installs the published 0.18.0 from the real tap.
# - Its Cellar binary is replaced by the #985 build (BIN, reports 0.18.0), so `update --auto` exists.
# - The tap's origin is pointed at a local bare repo whose next commit says 0.19.0 with a file://
#   tarball of the #985 build carrying version 0.19.0 (NEWBIN), so #985's real
#   `brew update` + `brew upgrade actual-software/actual/actual` installs it.
# - A local registry says latest is 0.19.0.
# Usage: mac-brew-window.sh <label> <plugin-tree> <actual-985-binary> <actual-985-binary-as-0.19.0> [agent] [--no-update]
#   --no-update: stop after the setup (installed 0.18.0 #985 build, tap and registry ready), for a live session to run the update.
set -uo pipefail
L="$1" SKILL=$(cd -- "$2" && pwd -P) BIN="$3" NEWBIN="$4" AGENT="${5:-claude}" MODE="${6:-}"
W=~/w/brewwin-$L; rm -rf "$W"; mkdir -p "$W/repo/.actual/rules" "$W/log" "$W/reg"
git -C "$W/repo" init -q; cp ~/w/x/e2e/rule-v2.md "$W/repo/.actual/rules/cross-cutting-persistence-abc123.md"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_ANALYTICS=1
BP=$(brew --prefix)
brew tap actual-software/actual >/dev/null 2>&1; TAP=$(brew --repo actual-software/actual)
brew uninstall --force actual >/dev/null 2>&1
git -C "$TAP" remote set-url origin https://github.com/actual-software/homebrew-actual
git -C "$TAP" fetch -q origin && git -C "$TAP" reset -q --hard origin/main
brew install actual-software/actual/actual > "$W/log/brew-install.txt" 2>&1; echo "brew install (published, from GitHub) exit=$?: $(brew list --versions actual)"
CB=$BP/Cellar/actual/0.18.0/bin/actual
chmod u+w "$CB"; cp "$BIN" "$CB"; chmod 555 "$CB"; echo "Cellar binary replaced with #985 build: $("$BP/bin/actual" --version)"
D=$W/dist; mkdir -p "$D"; cp "$NEWBIN" "$D/actual"; tar -C "$D" -czf "$D/actual-darwin-arm64.tar.gz" actual
SHA=$(shasum -a 256 "$D/actual-darwin-arm64.tar.gz" | cut -d' ' -f1)
git clone -q "$TAP" "$W/tap-src"
perl -0pi -e 's/version "0\.18\.0"/version "0.19.0"/; s#(on_arm do\n\s*)url "[^"]*"\n(\s*)sha256 "[^"]*"#${1}url "file://'"$D"'/actual-darwin-arm64.tar.gz"\n${2}sha256 "'"$SHA"'"#' "$W/tap-src/Formula/actual.rb"
git -C "$W/tap-src" -c user.email=t@t -c user.name=t commit -qam "actual 0.19.0 (local test release)"
git clone -q --bare "$W/tap-src" "$W/tap.git"; git -C "$TAP" remote set-url origin "file://$W/tap.git"
echo "local tap formula: $(grep -E 'version "|file://' "$W/tap-src/Formula/actual.rb" | tr -s ' ' | tr '\n' ' ')"
printf '{"latest":"0.19.0","minimum":"0.8.0"}' > "$W/reg/tags"
if ! curl -sf http://127.0.0.1:18784/tags >/dev/null; then (cd "$W/reg" && nohup python3 -m http.server 18784 --bind 127.0.0.1 > "$W/log/reg.txt" 2>&1 &); fi
for _ in $(seq 1 100); do curl -sf http://127.0.0.1:18784/tags >/dev/null && break; sleep 0.2; done; echo "registry: $(curl -s http://127.0.0.1:18784/tags)"
rm -rf ~/.actualai/actual
[ "$MODE" = --no-update ] && { echo "setup only: $W"; exit 0; }
export PATH="$BP/bin:$(dirname "$(command -v node)"):/usr/bin:/bin" ACTUAL_NO_TELEMETRY=1 \
  ACTUAL_UPDATE_REGISTRY_URL=http://127.0.0.1:18784/tags ACTUAL_HOOK_CACHE_DIR="$W/hc"
unset CI ACTUAL_CONFIG_DIR ACTUAL_CONFIG ACTUAL_CLI_SUBPROCESS ACTUAL_NO_UPDATE_CHECK
echo "which actual: $(command -v actual) -> $(readlink "$(command -v actual)"); --version before: $(actual --version)"
prompt() { printf '{"session_id":"r","hook_event_name":"UserPromptSubmit","prompt":"hi","cwd":"%s"}' "$W/repo" \
  | (cd "$W/repo" && CLAUDE_PROJECT_DIR="$W/repo" "$SKILL/hooks/turn-start.sh" 2>/dev/null); }
classify() { case "$1" in
  *"updating right now"*) echo updating ;;
  *"can't find the actual CLI"*|*"Actual needs the actual CLI"*) echo MISSING-install-advice ;;
  *"installed but does not run"*) echo BROKEN-reinstall-advice ;;
  *'"decision":"block"'*) echo other-block ;;
  *) echo ok ;; esac; }
s=$(perl -MTime::HiRes=time -e 'printf "%d", time*1000')
now() { echo $(( $(perl -MTime::HiRes=time -e 'printf "%d", time*1000') - s )); }
actual update --auto --agent "$AGENT" > "$W/log/update.out" 2> "$W/log/update.err" &
UPD=$!
: > "$W/log/samples"
while kill -0 $UPD 2>/dev/null; do
  t=$(now); have=$(command -v actual >/dev/null && [ -x "$(command -v actual)" ] && echo on-path || echo NOT-on-path); out=$(prompt)
  echo "$t $have $(classify "$out") took=$(( $(now) - t ))ms" >> "$W/log/samples"
  sleep 0.05
done
wait $UPD; echo "update --auto exit=$? in $(now)ms; stdout: $(tr '\n' ' ' < "$W/log/update.out" | cut -c1-200); stderr: $(tr '\n' ' ' < "$W/log/update.err" | cut -c1-300)"
echo "samples: $(wc -l < "$W/log/samples" | tr -d ' '); by result:"; awk '{print "  "$2, $3}' "$W/log/samples" | sort | uniq -c
echo "in-window samples (CLI not on PATH at hook start): $(awk '$2=="NOT-on-path"{print $1"ms:"$3":"$4}' "$W/log/samples" | tr '\n' ' ')"
echo "after: brew list --versions actual = $(brew list --versions actual); which actual -> $(readlink "$(command -v actual)"); actual --version = $(actual --version 2>&1)"
echo "a hook after the window: $(classify "$(prompt)")"

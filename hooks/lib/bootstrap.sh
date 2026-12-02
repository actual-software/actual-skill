#!/usr/bin/env bash
# bootstrap.sh - Shared preflight helpers for the actual plan-stage governance hooks.
#
# Sourced by plan-gate.sh, plan-approval.sh, impl-gate.sh, report-use-allow.sh,
# rules-brief.sh, preflight.sh, turn-start.sh, session-end.sh, session-summary.sh
# and gate-answer.sh, under Claude Code and under Codex (see "Host" below). Its
# own writes are the version cache and the refresh's kept news, both under
# ~/.cache/actual-skill (see installed_cli_version and adr_refresh_keep_news);
# the CLI's refresh step writes .actual/rules/ itself (see adr_refresh_step).
#
# Portability: bash 3.2+ (stock macOS) and Linux. Deliberately depends on NOTHING
# beyond bash builtins, `command`, `git`, and the POSIX `cat`, `mktemp`, `sleep`
# and `rm`. In particular it never parses JSON,
# so `jq` and `python3` are not required -- neither ships on stock macOS. JSON is
# only ever *written* here, which is trivial. Parsing the hook envelope is the
# CLI's job (see `actual plan-check --claude-hook`).
#
# Note: these scripts intentionally do NOT `set -e`. The governance gate must fail
# open -- an unexpected error has to leave the agent's work untouched, never abort
# a tool call. Errors are handled explicitly at each call site instead.

set -uo pipefail

# --- Host: Claude Code or Codex ---
#
# The same scripts serve both agents. hooks/hooks.json (Claude Code) runs them
# as they are; hooks/codex-user-hooks.json (Codex) runs every one with
# ACTUAL_HOOK_HOST=codex. Unset, or any other value, is Claude Code, so nothing
# about the Claude Code path depends on this variable being set. What differs
# under Codex, all of it decided by the helpers below:
#
#   - the CLI flag is --codex-hook, and the CLI shapes every reply for Codex,
#     whose parser rejects any key it does not know;
#   - the plan gate runs on Stop rather than on ExitPlanMode, which Codex lacks,
#     and the CLI reads the turn's mode from the rollout (plan-gate.sh);
#   - there is no CLAUDE_PROJECT_DIR (resolve_repo_root);
#   - a notice is a bare systemMessage (emit_pretooluse_notice);
#   - the CLI must be new enough for --codex-hook (cli_block_message);
#   - ACTUAL_PLUGIN_VERSION comes from .codex-plugin/plugin.json (end of file).
is_codex_host() {
  [ "${ACTUAL_HOOK_HOST:-}" = "codex" ]
}

# The flag that tells the CLI which hook contract to speak.
hook_flag() {
  if is_codex_host; then
    printf '%s' --codex-hook
  else
    printf '%s' --claude-hook
  fi
}

# --- Repo and rules discovery ---

# Canonicalize a directory path -- resolves symlinks and trailing slashes so two
# paths can be compared as plain strings. Fails for anything that is not a directory.
# `cd -P` resolves a `..` after a symlink as the kernel does; a plain `cd` drops it
# against the text first, so `root/link/..` would read as `root`.
canonical_dir() {
  [ -n "${1:-}" ] || return 1
  [ -d "$1" ] || return 1
  (cd -P -- "$1" 2>/dev/null && pwd -P) || return 1
}

# True when $2 is $1 itself or a directory beneath it. Both arguments must already
# be canonical.
is_within() {
  local outer="${1%/}" inner="$2"
  [ -n "$outer" ] || return 0        # "/" contains every absolute path
  [ "$inner" = "$outer" ] || [ "${inner#"${outer}/"}" != "$inner" ]
}

# Resolve the repository root the hook is running against -- the checkout whose
# .actual/rules/ must govern this decision.
#
# Two signals, neither sufficient alone:
#
#   CLAUDE_PROJECT_DIR  Claude Code's project root. It does NOT follow the session
#                       into a git worktree: it keeps naming the original checkout
#                       while the session works in another one, on another branch.
#   git toplevel of cwd The checkout actually being worked in. But when Claude Code
#                       was launched inside a subdirectory of a larger repository,
#                       this is the outer repo, not the subproject.
#
# When one contains the other, the DEEPER path is the more specific context and wins:
#
#   worktree   project=/repo, toplevel=/repo/.claude/worktrees/x  -> the worktree.
#              Claude Code puts worktrees under the project root, so the active
#              checkout is nested inside CLAUDE_PROJECT_DIR, not outside it.
#   monorepo   project=/repo/packages/api, toplevel=/repo         -> the subproject.
#   ordinary   the two are equal                                  -> either.
#
# Otherwise they are unrelated (a worktree created outside the project root, say) and
# the active checkout under cwd wins. All of this reads cwd rather than the hook
# envelope's `cwd` field, which would mean parsing JSON; Claude Code runs the hook
# from that directory, so the two agree.
#
# Codex sets no CLAUDE_PROJECT_DIR. It runs each hook from the session's working
# directory, the folder Codex was started in, which is the same signal: a
# subproject Codex was started in is deeper than the git toplevel and wins. A
# CLAUDE_PROJECT_DIR inherited from an enclosing Claude Code session names that
# session's project, not this one, so it is ignored there.
resolve_repo_root() {
  local project_dir here git_root

  here=$(pwd -P 2>/dev/null) || here="$PWD"
  if is_codex_host; then
    project_dir=$(canonical_dir "$here") || project_dir=""
  else
    project_dir=$(canonical_dir "${CLAUDE_PROJECT_DIR:-}") || project_dir=""
  fi

  git_root=$(git rev-parse --show-toplevel 2>/dev/null) || git_root=""
  if [ -n "$git_root" ]; then
    git_root=$(canonical_dir "$git_root") || git_root=""
  fi

  # Only one signal available.
  if [ -z "$project_dir" ]; then
    [ -n "$git_root" ] && { printf '%s' "$git_root"; return 0; }
    printf '%s' "$here"
    return 0
  fi
  if [ -z "$git_root" ]; then
    printf '%s' "$project_dir"
    return 0
  fi

  # Both known: the deeper of the two when nested, else the active checkout.
  if is_within "$project_dir" "$git_root"; then
    printf '%s' "$git_root"
    return 0
  fi
  if is_within "$git_root" "$project_dir"; then
    printf '%s' "$project_dir"
    return 0
  fi
  printf '%s' "$git_root"
}

# Directory holding the committed rule files. ACTUAL_RULES_DIR overrides it, which
# is how a monorepo points the gate at a subproject's rules. plan-gate.sh passes
# this path to the CLI as --rules-dir so scoring uses the same directory.
#
# $1 is an already-resolved repo root. Optional, and resolve_repo_root is called
# when it is absent -- but that call spawns `git rev-parse`, so a caller that
# needs the root anyway should resolve it once and pass it here rather than pay
# for a second spawn. rules-brief.sh runs on every Read and does exactly that.
rules_dir() {
  if [ -n "${ACTUAL_RULES_DIR:-}" ]; then
    printf '%s' "${ACTUAL_RULES_DIR}"
    return 0
  fi
  printf '%s/.actual/rules' "${1:-$(resolve_repo_root)}"
}

# Count the *.md rule files in a directory. Top level only -- the observed
# `.actual/rules/` layout is flat. Prints 0 for a missing or empty directory.
rules_count() {
  local dir="$1"
  [ -d "$dir" ] || { printf '0'; return 0; }

  local f count=0
  for f in "$dir"/*.md; do
    # Guards the literal glob pattern when nothing matches (no nullglob in bash 3.2).
    [ -e "$f" ] && count=$((count + 1))
  done
  printf '%s' "$count"
}

# True when this repo has committed rules to govern against. When false every hook
# must be a completely silent no-op, so installing the plugin never affects
# unrelated repositories.
#
# $1 is an already-resolved rules directory, for the same reason rules_dir takes
# a root: without it this re-resolves the directory, and therefore the repo root,
# from scratch.
rules_present() {
  [ "$(rules_count "${1:-$(rules_dir)}")" -gt 0 ]
}

# True inside a `claude` subprocess that actual-cli itself spawned (its
# conformance judge, stage-2 rank, or tailoring), which the CLI marks with
# ACTUAL_CLI_SUBPROCESS=1. Every hook must be a silent no-op there. Otherwise
# the subprocess's own Stop hook reruns `actual impl-check`, which spawns
# another subprocess, and so on -- an unbounded chain that holds the outer
# judge until its budget expires and leaves orphaned hooks spawning model
# calls after it gives up. actual-cli also passes disableAllHooks to those
# subprocesses; this is the backstop for a runner or Claude Code version
# where that flag doesn't take effect.
inside_actual_subprocess() {
  [ "${ACTUAL_CLI_SUBPROCESS:-}" = "1" ]
}

# --- On/off switches ---
#
# Each switch is an ACTUAL_* variable and, in Claude Code, a /plugin row, which
# Claude Code exports to every hook as CLAUDE_PLUGIN_OPTION_<KEY> with the key
# in capitals. $1 is the variable's value and $2 the row's. The variable wins in
# both directions, as it does for unattended_on; otherwise only a row saved as
# false turns a switch off, so an unset one, and every switch under Codex,
# which has no rows, stays on.
switch_on() {
  case "$1" in
    on) return 0 ;;
    off) return 1 ;;
  esac
  [ "$2" != "false" ]
}

# Every hook in this plugin. ACTUAL_PLAN_GATE=off is this switch's first name,
# from before the gates and briefing had switches of their own, and still turns
# everything off. Also true inside actual-cli's own subprocesses (see
# inside_actual_subprocess).
hooks_off() {
  [ "${ACTUAL_PLAN_GATE:-on}" = "off" ] && return 0
  switch_on "${ACTUAL_HOOKS:-}" "${CLAUDE_PLUGIN_OPTION_ALLHOOKS:-}" || return 0
  inside_actual_subprocess
}

# The plan check alone (plan-gate.sh).
plan_check_off() {
  hooks_off || ! switch_on "${ACTUAL_PLAN_CHECK:-}" "${CLAUDE_PLUGIN_OPTION_PLANCHECK:-}"
}

# The check of each turn's changes alone (impl-gate.sh).
impl_check_off() {
  hooks_off || ! switch_on "${ACTUAL_IMPL_CHECK:-}" "${CLAUDE_PLUGIN_OPTION_IMPLCHECK:-}"
}

# Rule briefing for $1, read or write. ACTUAL_RULES_BRIEF=off turns off both.
brief_off() {
  hooks_off && return 0
  [ "${ACTUAL_RULES_BRIEF:-on}" = "off" ] && return 0
  case "$1" in
    read) ! switch_on "${ACTUAL_RULES_BRIEF_READS:-}" "${CLAUDE_PLUGIN_OPTION_BRIEFREADS:-}" ;;
    *) ! switch_on "${ACTUAL_RULES_BRIEF_WRITES:-}" "${CLAUDE_PLUGIN_OPTION_BRIEFWRITES:-}" ;;
  esac
}

# True when a SessionStart envelope ($1) names source $2. A substring match with
# whitespace dropped, like is_deny_decision, so nothing parses JSON.
session_source_is() {
  local s="$1"
  s=${s// /}
  s=${s//$'\n'/}
  s=${s//$'\t'/}
  s=${s//$'\r'/}
  [ "${s#*\"source\":\"$2\"}" != "$s" ]
}

# True when a SessionStart envelope ($1) names source "startup": a session
# starting, rather than one resumed, cleared, compacted or forked. An envelope
# it cannot read counts as a later SessionStart, the gentler case.
is_session_startup() {
  session_source_is "$1" startup
}

# True when a Stop envelope ($1) says this Stop follows one a hook forced
# (stop_hook_active), matched the way is_session_startup matches.
is_stop_hook_active() {
  local s="$1"
  s=${s// /}
  s=${s//$'\n'/}
  s=${s//$'\t'/}
  s=${s//$'\r'/}
  [ "${s#*\"stop_hook_active\":true}" != "$s" ]
}

# --- CLI detection ---

have_actual() {
  command -v actual >/dev/null 2>&1
}

# The oldest CLI release this plugin supports. 0.20.0 is the first whose
# `adr refresh` adds a signed-in checkout with decisions to Actual AI by itself
# and reports it ("Added …"), or reports that it isn't there yet with
# `actual repo add`, which the session start relays. 0.19.2 is the first that
# upgrades a bun or pnpm install itself (`actual self-update`, and the
# `actual update --auto` preflight.sh runs). Below it the block names the bun
# or pnpm command (upgrade_advice), and after that one upgrade the CLI keeps
# itself current. 0.19.1 is the first whose
# `check-override --list-blocking` gives the override dialog each rule's
# decision and place (`rules`, `question`) and whose session summary names the
# latest check (`last_check`), which the transcript rows read. 0.19.0 is the
# first with `actual update --auto`, which preflight.sh runs as a session
# starts, and the one that writes the Codex hooks (`actual plugin update`).
# Raise it in the change that starts relying on a newer release, along with the
# requirement on docs.actual.ai's Install the plugin page. Below it, in a
# repository with rules, the hooks block
# (cli_block_message).
MIN_CLI_VERSION=0.20.0

# Seconds each `actual --version` a hook makes may take: the budget the mod
# gives each of its own spawns (SPAWN_TIMEOUT_MS in register.js).
CLI_CALL_TIMEOUT=2

# Seconds preflight.sh waits for `actual update --auto` as a session starts.
# The CLI keeps to a 20-second budget of its own; the rest of the hook (the
# refresh, the version check) must still fit in its 30-second timeout.
UPDATE_CALL_TIMEOUT=22

# The exit status actual-cli uses for a version refusal: this CLI is below the
# supported minimum, or the plugin that called it is. Only this status is a
# version block. Exit 3 stays an ordinary CLI failure (API and service errors).
# The CLI prints the reason, with what to run, as one line on stderr.
VERSION_BLOCK_EXIT=78

# Run `actual "$@"` with stdin closed and print its stdout. A call still running
# after CLI_CALL_TIMEOUT seconds is killed and fails with status 124, as
# timeout(1) does, which stock macOS lacks. Output goes through a file because
# npm's launcher runs the real binary as a child that inherits stdout, and a
# killed launcher would leave that child holding a pipe open. A CLI killed by
# SIGKILL from elsewhere, or a temp file that cannot be made, also gives 124.
run_actual() {
  run_actual_within "$CLI_CALL_TIMEOUT" /dev/null "$@"
}

# run_actual with the caller's limit ($1, whole seconds) and with stderr going
# to the file $2 rather than nowhere.
run_actual_within() {
  local limit="$1" errfile="$2" out pid watchdog status
  shift 2
  out=$(mktemp "${TMPDIR:-/tmp}/actual-cli.XXXXXX") || return 124
  actual "$@" </dev/null >"$out" 2>"$errfile" &
  pid=$!
  # The watchdog kills its own sleep when it is stopped, so a call that answers
  # in time leaves no process behind.
  ( sleeper=""
    trap '[ -n "$sleeper" ] && kill "$sleeper"; exit 0' TERM
    sleep "$limit" &
    sleeper=$!
    wait "$sleeper" && kill -KILL "$pid" ) </dev/null >/dev/null 2>&1 &
  watchdog=$!
  wait "$pid"
  status=$?
  kill "$watchdog" 2>/dev/null && wait "$watchdog" 2>/dev/null
  [ "$status" -eq 137 ] && status=124
  printf '%s' "$(<"$out")"
  rm -f "$out"
  return "$status"
}

# The installed CLI's version as MAJOR.MINOR.PATCH, from `actual --version`
# ("actual 0.8.0"). A pre-release suffix is dropped, so 0.8.0-rc.1 counts as
# 0.8.0. Prints nothing and fails when the output names no version or no answer
# came in time, with status 2 when `actual --version` itself fails: that CLI
# cannot run at all, as npm's launcher shows when its platform package is
# missing. A slow answer is not that, so it reads as an unreadable version.
cli_version() {
  local out status re='[0-9]+\.[0-9]+\.[0-9]+'
  out=$(run_actual --version)
  status=$?
  [ "$status" -eq 124 ] && return 1
  [ "$status" -eq 0 ] || return 2
  [[ $out =~ $re ]] || return 1
  printf '%s' "${BASH_REMATCH[0]}"
}

# True when version $1 is older than version $2. Each dot-separated part is
# compared as a number, so 0.10.0 is newer than 0.8.0.
version_older_than() {
  local a="$1." b="$2." x y
  while [ -n "$a" ] && [ -n "$b" ]; do
    x=${a%%.*} y=${b%%.*}
    [ "$x" -lt "$y" ] && return 0
    [ "$x" -gt "$y" ] && return 1
    a=${a#*.} b=${b#*.}
  done
  return 1
}

# True when a plan-check/impl-check exit 2 came from the CLI rejecting its own
# invocation (clap argument parsing: a bad ACTUAL_IMPL_CHECK_MAX_ROUNDS value,
# a version-skewed flag) rather than from a deny. Every clap error starts with
# "error: "; the CLI's deny reasons never do. Rejected before the judge ran, so
# no round limit ever breaks the loop -- the gates must fail open on this, not
# block.
is_cli_usage_error() {
  local err
  err=$(<"$1") || return 1
  case "$err" in
    'error: '*) return 0 ;;
  esac
  return 1
}

# --- Versions the plugin needs ---
#
# MIN_CLI_VERSION above is the plugin's one minimum for the hooks.

# The installed CLI's version is a property of the binary, so it is cached on
# disk, keyed by the binary's absolute path, instead of spawning
# `actual --version` on every edit, prompt and Stop. An entry is valid only
# while it is newer than the binary (`-nt`, a builtin: a hit spawns nothing).
# That test cannot see a replacement that keeps an older mtime, which is what
# Homebrew does (it installs the release archive's build time). So `refresh`
# reads the version again: preflight passes it at every SessionStart and
# turn-start at every prompt, which bounds a stale entry to one turn, and only
# a version that was read is stored. A cache that cannot be read or written is
# a miss, never an error.
#
# The same cache holds a CLI's lack of `adr refresh` (adr_refresh_step), under a
# name of its own: $1 is that name.
cli_cache_file() {
  local bin
  bin=$(command -v actual) || return 1
  [ -n "$bin" ] || return 1
  # PATH may name a relative directory; two working directories would share a key.
  case "$bin" in /*) ;; *) bin="$PWD/${bin#./}" ;; esac
  cache_path "$1" "$bin"
}

# Print the cache entry named $1 for the absolute path $2, under
# ACTUAL_HOOK_CACHE_DIR or else actual-skill in the user's cache directory.
# Fails when neither can be named.
cache_path() {
  local base="${ACTUAL_HOOK_CACHE_DIR:-}" key
  if [ -z "$base" ]; then
    [ -n "${XDG_CACHE_HOME:-${HOME:-}}" ] || return 1
    base="${XDG_CACHE_HOME:-$HOME/.cache}/actual-skill"
  fi
  # `_` -> `_u`, `/` -> `_s`: unambiguous, so distinct paths never share a key.
  key=${2//_/_u}
  printf '%s/%s-%s' "$base" "$1" "${key//\//_s}"
}

# Write verdict $2 to cache entry $1. Owner-only directory, atomic replace:
# best effort, every failure ignored.
store_cli_verdict() {
  local file="$1" verdict="$2" dir="${1%/*}" tmp="$1.$$"
  { mkdir -p "$dir" && chmod 700 "$dir" 2>/dev/null; [ -O "$dir" ] \
    && printf '%s\n' "$verdict" >"$tmp" && mv -f "$tmp" "$file"; } 2>/dev/null \
    || rm -f "$tmp" 2>/dev/null
}

# cli_version through the cache above. $1 = refresh skips the read and rewrites
# the entry; $1 = cached reads only the entry and fails without one, spawning
# nothing. Same output and statuses as cli_version.
installed_cli_version() {
  local file="" bin cached="" out status re='^[0-9]+\.[0-9]+\.[0-9]+$'
  file=$(cli_cache_file version) || file=""
  if [ -n "$file" ] && [ "${1:-}" != refresh ]; then
    bin=$(command -v actual)
    # Only an entry this user owns, in a directory this user owns: one planted
    # by someone else could block every edit, or skip the version floors.
    if [ -f "$file" ] && [ -O "$file" ] && [ -O "${file%/*}" ] && [ "$file" -nt "$bin" ]; then
      IFS= read -r cached <"$file" || true
      if [[ $cached =~ $re ]]; then
        printf '%s' "$cached"
        return 0
      fi
    fi
  fi
  [ "${1:-}" = cached ] && return 1
  out=$(cli_version)
  status=$?
  [ "$status" -eq 0 ] || return "$status"
  [ -n "$file" ] && store_cli_verdict "$file" "$out"
  printf '%s' "$out"
}

# --- The ADR refresh step (`actual adr refresh`) ---
#
# Every hook here but session-end.sh runs this before anything else, so each one
# reads rule files that are in step: signed out the CLI rewrites .actual/rules/
# from the accepted, normalized files in docs/adr/, and signed in from the
# repository's decisions in Actual AI, keeping the last good copy when the API is
# slow. Signed in, outside CI, a checkout with decisions that its organization
# doesn't have yet is added to Actual AI by the refresh itself, without asking:
# its `message` then starts "Added", says how to undo it, and is relayed once
# like any news. When that add fails or is refused, or CI is set, the rules
# come from docs/adr/ and a problem names `actual repo add` or `actual login`. A repository whose docs/adr/
# holds decisions and no rule files is governed from its first hook call.
# `rules brief`, `plan-check` and `impl-check` never refresh by themselves, so a
# check run directly, as a review does, still judges the rule files committed at
# its head.
#
# The CLI exits 0 whatever happens once its arguments parse, and prints a JSON
# report whose `message` is set only when a person should hear something
# (rule files changed, the list of unnormalized files changed, a recommendation)
# and is recorded as said. So the hooks that can hand context to the agent
# (preflight.sh and turn-start.sh) pass it on, and the rest keep it on disk
# until one of them runs (adr_refresh_keep_news). Its `problems` (a slow API, a
# sign-in being renewed) come back on every call, so only a session start
# relays them.
#
# A CLI without the command (every release before it) answers with clap's
# "unrecognized subcommand", exit 2. That answer is cached per binary like the
# version above, so such a CLI costs one spawn and then none until
# the binary changes or a session start or prompt asks again. A version
# comparison would not do: a build from actual-cli's main reports the last
# release's number and has the command.

# The time box, by where the step runs. --timeout-ms bounds only the read from
# Actual AI; the docs/adr/ scan and the CLI's lock on its record (up to 500 ms)
# come on top, so each call also runs under a watchdog of whole seconds. A tool
# call's hook may have 2 seconds in all (rules-brief.sh), so its refresh gets
# half a second and is stopped at one. A turn's boundary gets the CLI's default.
ADR_REFRESH_TOOL_MS=500
ADR_REFRESH_TOOL_LIMIT=1
ADR_REFRESH_TURN_MS=1000
ADR_REFRESH_TURN_LIMIT=2

# A tool call's hook refreshes at most once every ACTUAL_ADR_REFRESH_EVERY seconds
# (300 by default; 0 is every call) per checkout, counted from the last refresh
# any hook started there, so an agent's few hundred tool calls a session cost a
# handful of refreshes. A session start, prompt, plan exit and Stop refresh every
# time, so the checks always read rule files as fresh as Actual AI's answer. The
# stamp is written before the CLI runs: a slow or unreachable Actual AI is waited
# on once per window, and hooks running at once don't all refresh.
ADR_REFRESH_TOOL_EVERY_DEFAULT=300

# What the last adr_refresh_step did: ran, off (a switch, or ACTUAL_RULES_DIR
# outside a .actual/rules/ the refresh writes), no-cli, unsupported, recent (a
# tool call's hook within the window above) or failed.
ADR_REFRESH_STATE=""
# The CLI's JSON report when it ran, trimmed.
ADR_REFRESH_REPORT=""
# The root the refresh reads and writes: the repository root, or the directory
# holding ACTUAL_RULES_DIR's .actual/rules/. Empty when none applies.
ADR_REFRESH_ROOT=""
# resolve_repo_root's answer when the step asked for it, for a hook that needs
# the same answer and would otherwise spawn `git rev-parse` again.
ADR_REFRESH_REPO_ROOT=""

# Run the refresh for this hook. $1 is tool or turn (the time box above); $2 =
# recheck asks a CLI again that the cache says has no refresh, which preflight.sh
# does once a session and turn-start.sh once a prompt, as they re-read the
# installed version. Returns 0 when the refresh ran and its report is in
# ADR_REFRESH_REPORT, 1 otherwise; a failure of any kind leaves the hook to go on
# exactly as it would have. ADR_REFRESH_EXIT holds the CLI's exit status when it
# ran at all, for rules-brief.sh's ACTUAL_HOOK_DEBUG trace.
ADR_REFRESH_EXIT=""
adr_refresh_step() {
  local tier="$1" mode="${2:-}" ms limit errfile status file="" verdict="" rules
  ADR_REFRESH_STATE=off ADR_REFRESH_REPORT="" ADR_REFRESH_ROOT="" ADR_REFRESH_REPO_ROOT="" ADR_REFRESH_EXIT=""
  if hooks_off; then
    return 1
  fi

  # The refresh writes <root>/.actual/rules/, so a rules directory moved
  # elsewhere names its root only when it is such a folder itself. A relative
  # one counts from the working directory, as rules_present reads it.
  if [ -n "${ACTUAL_RULES_DIR:-}" ]; then
    rules=${ACTUAL_RULES_DIR%/}
    case "$rules" in
      /*) ;;
      *) rules="${PWD%/}/${rules#./}" ;;
    esac
    case "$rules" in
      */.actual/rules) ADR_REFRESH_ROOT=${rules%/.actual/rules} ;;
      *) return 1 ;;
    esac
    [ -n "$ADR_REFRESH_ROOT" ] || ADR_REFRESH_ROOT=/
  else
    ADR_REFRESH_REPO_ROOT=$(resolve_repo_root)
    ADR_REFRESH_ROOT=$ADR_REFRESH_REPO_ROOT
  fi

  [ "${ACTUAL_ADR_REFRESH:-on}" = "off" ] && return 1
  ADR_REFRESH_STATE=no-cli
  have_actual || return 1

  # The cached "no refresh", read the way installed_cli_version reads its entry:
  # only while it is newer than the binary.
  ADR_REFRESH_STATE=unsupported
  file=$(cli_cache_file adr-refresh) || file=""
  if [ -n "$file" ] && [ "$mode" != recheck ] && [ -f "$file" ] \
     && [ "$file" -nt "$(command -v actual)" ]; then
    IFS= read -r verdict <"$file" || true
    [ "$verdict" = unsupported ] && return 1
  fi

  ADR_REFRESH_STATE=recent
  adr_refresh_stamp "$tier" || return 1

  ADR_REFRESH_STATE=failed
  ms=$ADR_REFRESH_TURN_MS limit=$ADR_REFRESH_TURN_LIMIT
  if [ "$tier" = tool ]; then
    ms=$ADR_REFRESH_TOOL_MS limit=$ADR_REFRESH_TOOL_LIMIT
  fi
  errfile=$(mktemp "${TMPDIR:-/tmp}/actual-adr-refresh.XXXXXX") || return 1
  ADR_REFRESH_REPORT=$(run_actual_within "$limit" "$errfile" \
    adr refresh --json --root "$ADR_REFRESH_ROOT" --timeout-ms "$ms")
  status=$?
  ADR_REFRESH_EXIT=$status
  if [ "$status" -eq 2 ] && is_unrecognized_adr_refresh "$errfile"; then
    rm -f "$errfile"
    ADR_REFRESH_STATE=unsupported ADR_REFRESH_REPORT=""
    [ -n "$file" ] && store_cli_verdict "$file" unsupported
    return 1
  fi
  rm -f "$errfile"
  ADR_REFRESH_REPORT=${ADR_REFRESH_REPORT#"${ADR_REFRESH_REPORT%%[![:space:]]*}"}
  ADR_REFRESH_REPORT=${ADR_REFRESH_REPORT%"${ADR_REFRESH_REPORT##*[![:space:]]}"}
  case "$status:$ADR_REFRESH_REPORT" in
    '0:{'*'}') ;;
    *) ADR_REFRESH_REPORT=""; return 1 ;;
  esac
  ADR_REFRESH_STATE=ran
  # A cached "no refresh" this run disproves goes, so no later hook skips it.
  [ -n "$file" ] && [ -f "$file" ] && rm -f "$file" 2>/dev/null
  return 0
}

# Fails when tier $1 is tool and a hook started a refresh of this checkout less
# than the window above ago; otherwise records that one starts now. The stamp
# holds the start in epoch seconds, read with a builtin; bash 3.2 (macOS) has no
# clock builtin, so there it costs one `date`. A stamp that can't be read or
# written never stops a refresh. A clock set back past the stamp starts over.
adr_refresh_stamp() {
  local every="${ACTUAL_ADR_REFRESH_EVERY:-$ADR_REFRESH_TOOL_EVERY_DEFAULT}" file now last=""
  case "$every" in ''|*[!0-9]*) every=$ADR_REFRESH_TOOL_EVERY_DEFAULT ;; esac
  file=$(cache_path refreshed-at "$ADR_REFRESH_ROOT") || return 0
  printf -v now '%(%s)T' -1 2>/dev/null || now=$(date +%s 2>/dev/null) || return 0
  case "$now" in ''|*[!0-9]*) return 0 ;; esac
  if [ "$1" = tool ] && [ "$every" -gt 0 ] && [ -f "$file" ]; then
    IFS= read -r last <"$file" 2>/dev/null || true
    # A leading zero would read as octal in $(( )); this hook never writes one.
    case "$last" in
      ''|*[!0-9]*|0*) ;;
      *) [ "$last" -le "$now" ] && [ $((now - last)) -lt "$every" ] && return 1 ;;
    esac
  fi
  store_cli_verdict "$file" "$now"
  return 0
}

# The step as the hooks run it that cannot hand context to the agent: its news
# waits on disk for one that can.
adr_refresh_first() {
  adr_refresh_step "$1" && adr_refresh_keep_news
  return 0
}

# True when stderr ($1) is clap refusing the command itself: `refresh` on a CLI
# with `adr` (0.14.0 to 0.16.0), or `adr` on one older than that.
is_unrecognized_adr_refresh() {
  local err
  err=$(<"$1") || return 1
  case "$err" in
    *"unrecognized subcommand 'refresh'"*|*"unrecognized subcommand 'adr'"*) return 0 ;;
  esac
  return 1
}

# True when report $1 has a message. Its `message` key is always there, null
# when nothing is news, and the CLI pretty-prints it, so a glob decides without
# scanning a long report byte by byte on a tool call's budget.
adr_refresh_has_news() {
  case "$1" in
    *'"message": null'*|*'"message":null'*) return 1 ;;
    *'"message"'*) return 0 ;;
  esac
  return 1
}

# The directory where reports with news wait for preflight.sh or turn-start.sh:
# one per checkout, keyed by its root, under the plugin's cache directory.
adr_refresh_news_dir() {
  [ -n "$1" ] || return 1
  cache_path adr-refresh-news "$1"
}

# Keep the last step's report for the next hook that hands news to the agent,
# when it has any. A file per report, written whole and then renamed, so
# concurrent hooks never mix two. At most 20 wait for one checkout: a refresh
# that repeats itself on every call (its record can't be saved) stops adding.
adr_refresh_keep_news() {
  local dir f n=0 tmp
  [ "$ADR_REFRESH_STATE" = ran ] && adr_refresh_has_news "$ADR_REFRESH_REPORT" || return 0
  dir=$(adr_refresh_news_dir "$ADR_REFRESH_ROOT") || return 0
  for f in "$dir"/report.*; do
    [ -e "$f" ] && n=$((n + 1))
  done
  [ "$n" -lt 20 ] || return 0
  { mkdir -p "$dir" && chmod 700 "$dir"; } 2>/dev/null
  [ -O "$dir" ] || return 0
  tmp=$(mktemp "$dir/.report.XXXXXX" 2>/dev/null) || return 0
  { printf '%s\n' "$ADR_REFRESH_REPORT" >"$tmp" && mv -f "$tmp" "$dir/report.${tmp##*.}"; } 2>/dev/null \
    || rm -f "$tmp" 2>/dev/null
  return 0
}

# The refresh's news as the agent reads it, JSON-string-escaped for a hook's
# context: every report kept for this checkout, oldest first, then the last
# step's own, each message said once. A kept report is taken by renaming it
# first, so two hooks never both hand it on. $1 = problems adds the last step's
# problems, which only preflight.sh passes. Prints nothing when there is no news.
#
# Built in escaped form throughout: the messages come out of the CLI's JSON
# still escaped (extract_json_string_field), so they go back into JSON as they
# are, and only this function's own sentences pass through json_escape.
adr_refresh_news() {
  local LC_ALL=C with_problems="${1:-}" dir f g taken report msg body="" seen=$'\n' recommends="" problems="" item
  local -a kept=()
  if dir=$(adr_refresh_news_dir "$ADR_REFRESH_ROOT"); then
    # A report claimed by a hook that died before reading it (killed at its
    # timeout, say) stays as .taken.<id>.<pid>. Once that process is gone it
    # waits like any other report; kill -0 is a builtin, so this forks nothing.
    for f in "$dir"/.taken.*; do
      [ -e "$f" ] || continue
      case "${f##*.}" in
        ''|*[!0-9]*) continue ;;
      esac
      kill -0 "${f##*.}" 2>/dev/null && continue
      g="${f%.*}"
      mv -f "$f" "$dir/report.${g##*.taken.}" 2>/dev/null || true
    done
    for f in "$dir"/report.*; do
      [ -e "$f" ] || continue
      taken="$dir/.taken.${f##*.}.$$"
      mv -f "$f" "$taken" 2>/dev/null || continue
      # Insertion by age, with test's builtin -nt; a handful at most.
      local -a sorted=()
      local placed=0
      for g in ${kept[@]+"${kept[@]}"}; do
        if [ "$placed" = 0 ] && [ "$g" -nt "$taken" ]; then
          sorted+=("$taken")
          placed=1
        fi
        sorted+=("$g")
      done
      [ "$placed" = 1 ] || sorted+=("$taken")
      kept=("${sorted[@]}")
    done
  fi

  for f in ${kept[@]+"${kept[@]}"} -; do
    if [ "$f" = - ]; then
      [ "$ADR_REFRESH_STATE" = ran ] || continue
      report=$ADR_REFRESH_REPORT
    else
      report=$(<"$f") || report=""
      rm -f "$f" 2>/dev/null
    fi
    msg=$(extract_json_string_field "$report" message) || continue
    [ -n "$msg" ] || continue
    case "$seen" in *$'\n'"$msg"$'\n'*) continue ;; esac
    seen="${seen}${msg}"$'\n'
    body="${body:+${body}\\n\\n}${msg}"
    case "$(extract_json_string_field "$report" recommendation)" in
      adr-bootstrap) recommends=bootstrap ;;
      normalize) recommends=normalize ;;
    esac
  done

  if [ "$with_problems" = problems ] && [ "$ADR_REFRESH_STATE" = ran ]; then
    # Only what the person can act on. From 0.20.0 every such problem names
    # its fix, `actual login` (a sign-in refused, an organization left) or
    # `actual repo add` (a repository not in Actual AI yet, removed by an
    # admin, or named like another on a different host; `actual repo link` or
    # `actual repo add --separate` when two repositories share its first
    # commit), and the rule files then come from docs/adr/. 'No connected
    # repository' is the older CLIs'. The CLI's own add is `message` news
    # above. A slow Actual AI or a renewal in the background mends itself, and
    # the rule files stay as they were meanwhile.
    while IFS= read -r item; do
      case "$item" in
        *'`actual login`'*|*'`actual repo '*|'No connected repository'*) problems="${problems}\\n- ${item}" ;;
      esac
    done <<EOF
$(json_string_array_items "$ADR_REFRESH_REPORT" problems)
EOF
  fi
  [ -n "$body" ] || [ -n "$problems" ] || return 0

  local text lead="The actual CLI's ADR refresh, which this plugin runs before each of its hooks,"
  if [ -n "$body" ]; then
    text="$(json_escape "${lead} has news for the user:")\\n\\n${body}"
    [ -n "$problems" ] && text="${text}\\n\\n$(json_escape "It also reported:")${problems}"
  else
    text="$(json_escape "${lead} reported:")${problems}"
  fi
  case "$recommends" in
    bootstrap)
      text="${text}\\n\\n$(json_escape "The adr-bootstrap skill it names sets up this repository's ADRs: it converts any it finds in another ADR tool's folder after one question, then asks whether to draft a first set for what they don't cover. Ask the user once, at the end of your next reply, whether they want it, and start it only if they say yes. After a no, don't offer it again this session.")"
      ;;
    normalize)
      text="${text}\\n\\n$(json_escape "The files it lists are ADRs in another format, which no check reads yet. Offer once, at the end of your next reply, to convert them with the adr-bootstrap skill, and start it only if they say yes. It converts the ones the CLI reads on its own after one question, goes through the rest with the user, then asks whether to draft ADRs for what they don't cover, so it never drafts these files again beside the originals. After a no, don't offer it again this session.")"
      ;;
  esac
  printf '%s' "${text}\\n\\n$(json_escape "Pass this on to the user in your next reply, briefly and in your own words, then carry on with what they asked. Don't edit docs/adr/ or .actual/rules/ because of it unless they ask you to.")"
}

# The string items of the first "<field>" array in a JSON document, one per
# line, each still JSON-string-escaped the way extract_json_string_field leaves
# a value (an escaped string holds no raw newline, so the lines are
# unambiguous). A byte scan, never a parse; prints nothing and fails when the
# field is absent or is not an array of strings.
json_string_array_items() {
  local LC_ALL=C key="\"$2\"" rest before c i len out="" items=""
  # The text before the key's first occurrence, then what follows it: bash
  # takes ${1#*"$key"} in time quadratic in the offset, seconds for a report
  # of a few hundred kilobytes, and this suffix strip in linear time.
  before=${1%%"$key"*}
  [ "$before" != "$1" ] || return 1
  rest=${1:${#before}+${#key}}
  i=0 len=${#rest}
  while [ "$i" -lt "$len" ]; do
    case "${rest:$i:1}" in
      ' '|$'\t'|$'\n'|$'\r') i=$((i + 1)) ;;
      ':') i=$((i + 1)); break ;;
      *) return 1 ;;
    esac
  done
  while [ "$i" -lt "$len" ]; do
    case "${rest:$i:1}" in
      ' '|$'\t'|$'\n'|$'\r') i=$((i + 1)) ;;
      '[') i=$((i + 1)); break ;;
      *) return 1 ;;
    esac
  done
  while [ "$i" -lt "$len" ]; do
    c="${rest:$i:1}"
    case "$c" in
      ' '|$'\t'|$'\n'|$'\r'|,) i=$((i + 1)); continue ;;
      ']') printf '%s' "$items"; return 0 ;;
      '"') i=$((i + 1)) ;;
      *) return 1 ;;
    esac
    out=""
    while :; do
      [ "$i" -lt "$len" ] || return 1
      c="${rest:$i:1}"
      if [ "$c" = '\' ]; then
        out="${out}${c}${rest:$((i + 1)):1}"
        i=$((i + 2))
        continue
      fi
      i=$((i + 1))
      [ "$c" = '"' ] && break
      out="${out}${c}"
    done
    items="${items}${out}"$'\n'
  done
  return 1
}

# How many files under $1/docs/adr/ could be decisions, by the walk the CLI's
# refresh makes: Markdown up to three levels down, leaving out docs/adr/drafts/
# and an index, a README or a template by its name. Builtins only.
docs_adr_decision_files() {
  local dir="$1/docs/adr" f n=0
  if [ -d "$dir" ]; then
    for f in "$dir"/*.md "$dir"/*/*.md "$dir"/*/*/*.md; do
      [ -f "$f" ] || continue
      case "$f" in "$dir"/drafts/*) continue ;; esac
      case "${f##*/}" in
        [Rr][Ee][Aa][Dd][Mm][Ee].md|[Ii][Nn][Dd][Ee][Xx].md|*[Tt][Ee][Mm][Pp][Ll][Aa][Tt][Ee].md) continue ;;
      esac
      n=$((n + 1))
    done
  fi
  printf '%s' "$n"
}

# --- When the hooks must block ---
#
# In a repository with committed rules, governance either runs or stops the
# agent: a CLI that is missing, cannot run, or is older than this plugin needs
# would otherwise leave the user believing their work is checked when it is
# not. Each hook blocks in its own event's way (emit_version_block), and the
# message says what to install or run. The CLI makes the same call from its
# side: it refuses a plugin, or itself, that is too old with exit
# VERSION_BLOCK_EXIT and a one-line message on stderr (version_refusal).

# Prints why the hooks must block for the rules directory $1, and fails when
# they need not. $2 = refresh reads the installed version afresh (see
# installed_cli_version). A version that cannot be read, or not in time, is not
# a reason to block: the CLI's own exit status decides then.
cli_block_message() {
  local dir="$1" cur status need="$MIN_CLI_VERSION"
  # npm and Homebrew may remove the old binary for a moment while actual
  # upgrades itself; then this is an update, not a missing CLI.
  if ! have_actual && cli_upgrade_in_progress; then
    sleep 1
    if ! have_actual; then
      printf '%s' 'The actual CLI is updating right now. Try again in a minute.'
      return 0
    fi
  fi
  if ! have_actual; then
    printf "Actual can't find the actual CLI on this session's PATH. %s, or add the folder that holds it to the PATH your agent starts with. %s" "$(install_advice)" "$OFF_SWITCH_ADVICE"
    return 0
  fi
  cur=$(installed_cli_version "${2:-}")
  status=$?
  # `actual --version` failed: installed, but broken (npm's launcher without its
  # platform package, say), which `brew install` would leave as it is.
  if [ "$status" -eq 2 ] && cli_upgrade_in_progress; then
    printf '%s' 'The actual CLI is updating right now. Try again in a minute.'
    return 0
  fi
  if [ "$status" -eq 2 ]; then
    printf 'The actual CLI is installed but does not run. %s, then try again. %s' "$(reinstall_advice)" "$OFF_SWITCH_ADVICE"
    return 0
  fi
  [ "$status" -eq 0 ] || return 1
  version_older_than "$cur" "$need" || return 1
  printf 'This Actual plugin needs actual %s or newer (you have %s). %s, then try again. %s' \
    "$need" "$cur" "$(upgrade_advice)" "$OFF_SWITCH_ADVICE"
}

# The way out each block names, for a person who wants to work here without
# Actual until the CLI is fixed.
OFF_SWITCH_ADVICE='To work here without Actual for now, start your agent with ACTUAL_HOOKS=off.'

# True while an upgrade of actual holds the CLI's self-update lock (an flock
# on <config dir>/self-update.lock, held while npm or Homebrew runs). Needs
# perl, which macOS and Linux ship; without it this is false.
cli_upgrade_in_progress() {
  local lock
  lock="$(cli_config_dir)/self-update.lock"
  [ -f "$lock" ] && command -v perl >/dev/null 2>&1 || return 1
  # Only EWOULDBLOCK means held: another error (an NFS home, where an
  # exclusive lock needs a file open for writing, say) is not an update.
  perl -MFcntl=:flock -e 'open(my $f, "+<", $ARGV[0]) or exit 1; exit(flock($f, LOCK_EX | LOCK_NB) ? 1 : ($!{EWOULDBLOCK} ? 0 : 1))' "$lock" 2>/dev/null
}

# The CLI's config directory, found in the order actual-cli's
# config::paths::config_dir uses.
cli_config_dir() {
  if [ -n "${ACTUAL_CONFIG:-}" ]; then
    printf '%s' "${ACTUAL_CONFIG%/*}"
  else
    printf '%s' "${ACTUAL_CONFIG_DIR:-${HOME:-}/.actualai/actual}"
  fi
}

# For a CLI older than MIN_CLI_VERSION, as a session starts: forget what its
# update check remembers, so the `actual update --auto` that preflight.sh runs
# next asks the registry and tries the upgrade now. 0.19.0 and 0.19.1 trust a
# registry answer for a day (update-check.yaml) and try each release once a day
# (cli-<version>.stamp), so without this a release out since their last lookup
# waits up to a day, and the hooks block until then. Both are only a cache:
# the next lookup writes them again. Nothing is removed for a CLI the cached
# version says is new enough. Only the cache is read, so this spawns nothing
# and a CLI that hangs costs no more time here: with no cached version (the
# first session after the binary changed) both are removed, and a cache from
# before an upgrade that kept the binary's mtime can only name an older
# version. Either costs one registry lookup.
forget_update_check_if_too_old() {
  local cur dir
  if cur=$(installed_cli_version cached); then
    version_older_than "$cur" "$MIN_CLI_VERSION" || return 0
  fi
  dir=$(cli_config_dir)
  rm -f "${dir}/update-check.yaml" "${dir}"/cli-*.stamp 2>/dev/null
  return 0
}

# How to install the CLI, as a sentence without its full stop.
install_advice() {
  printf '%s' 'Install it with "brew install actual-software/actual/actual" or "npm install -g @actualai/actual"'
}

# How the actual on PATH was installed, from where its command leads: brew,
# npm, bun or pnpm; else download for a release build no package manager owns,
# which `actual self-update` replaces, as the CLI itself reports it
# (cli_reports_download); or nothing (status 1) for anything else. Homebrew, npm and
# bun link bin/actual into the package (one readlink); bun's node_modules sits
# beside its bun.lock (or bun.lockb) wherever its global directory is; pnpm's
# bin holds a script that runs the package from its global directory. bun's
# rule is the one actual-cli's Channel::of_executable (src/update_check.rs)
# uses; Homebrew and pnpm are read from the PATH entry here, where the CLI reads
# its own binary's path. The plugin can't ask the CLI, which may not run or may
# be older than 0.19.2, which calls bun and pnpm installs npm.
cli_install_method() {
  cli_install_method_from_path && return 0
  have_actual && cli_reports_download && printf 'download'
}

# True when the actual on PATH says it is a release build no package manager
# owns: from 0.19.0, `actual version --json` reports `channel` "other" with
# `upgrade_command` "actual self-update" for one, and no command for a build
# from source, which self-update refuses. An older CLI, or one that doesn't
# answer in time, isn't one. Asked only for advice, so only when a hook blocks
# or offers an upgrade. The JSON is matched as text, as is_deny_decision does.
cli_reports_download() {
  local out
  out=$(run_actual version --json) || return 1
  out=${out// /}
  out=${out//$'\n'/}
  [ "${out#*\"channel\":\"other\"}" != "$out" ] \
    && [ "${out#*\"upgrade_command\":\"actualself-update\"}" != "$out" ]
}

# cli_install_method, from the PATH entry alone.
cli_install_method_from_path() {
  local bin target modules
  bin=$(command -v actual 2>/dev/null) || return 1
  if [ -L "$bin" ]; then
    target=$(readlink "$bin") || return 1
    case "$target" in
      /*) ;;
      *) target="${bin%/*}/${target}" ;;
    esac
    case "$target" in
      */Cellar/actual/*) printf 'brew'; return 0 ;;
      */node_modules/@actualai/actual/*)
        # The outermost node_modules, and the folder that holds it.
        modules=${target%%/node_modules/*}
        if [ -e "${modules}/bun.lock" ] || [ -e "${modules}/bun.lockb" ]; then
          printf 'bun'
        else
          printf 'npm'
        fi
        return 0
        ;;
    esac
    return 1
  fi
  if [ -f "$bin" ] && grep -q '/global/.*/node_modules/@actualai/actual/' "$bin" 2>/dev/null; then
    printf 'pnpm'
    return 0
  fi
  return 1
}

# How to upgrade a CLI older than MIN_CLI_VERSION, as a sentence without its
# full stop: the command for how it was installed (cli_install_method), or
# Homebrew's and npm's when that can't be told. A CLI before 0.19.2 can't
# upgrade a bun or pnpm install itself, so name the tool's command. pnpm's asks
# for at least MIN_CLI_VERSION: under pnpm 11's default minimum release age,
# @latest can pick an older release than the one the plugin needs. A
# downloaded release build upgrades itself with `actual self-update`.
upgrade_advice() {
  case "$(cli_install_method)" in
    brew) printf '%s' 'Upgrade it with "brew update && brew upgrade actual-software/actual/actual"' ;;
    npm) printf '%s' 'Upgrade it with "npm install -g @actualai/actual@latest"' ;;
    bun) printf '%s' 'Upgrade it with "bun add -g @actualai/actual@latest"' ;;
    pnpm) printf 'Upgrade it with "pnpm add -g '\''@actualai/actual@>=%s'\''"' "$MIN_CLI_VERSION" ;;
    download) printf '%s' 'Upgrade it with "actual self-update"' ;;
    *) printf '%s' 'Upgrade it the way you installed it, with "brew update && brew upgrade actual-software/actual/actual" or "npm install -g @actualai/actual@latest"' ;;
  esac
}

# How to reinstall a CLI that is installed but does not run, as a sentence
# without its full stop, by install method as upgrade_advice, from the PATH
# alone: a CLI that doesn't run can't say it was downloaded.
reinstall_advice() {
  case "$(cli_install_method_from_path)" in
    brew) printf '%s' 'Reinstall it with "brew reinstall actual-software/actual/actual"' ;;
    npm) printf '%s' 'Reinstall it with "npm install -g @actualai/actual"' ;;
    bun) printf '%s' 'Reinstall it with "bun add -g @actualai/actual"' ;;
    pnpm) printf '%s' 'Reinstall it with "pnpm add -g @actualai/actual"' ;;
    *) printf '%s' 'Reinstall it the way you installed it, with "brew reinstall actual-software/actual/actual" or "npm install -g @actualai/actual"' ;;
  esac
}

# For a repository whose docs/adr/ holds decision files while .actual/rules/
# holds none, which nothing blocks: no check reads those decisions, and the
# refresh is what writes their rule files. $1 is how many files
# (docs_adr_decision_files), $2 the refresh step's state and $3 the installed
# version, which the upgrade advice names. Offered at a pause: the session
# loses nothing it had before.
docs_adr_without_rules_notice() {
  local n="$1" state="$2" installed="${3:-}" lead ask
  lead="This repository keeps ${n} decision file(s) under docs/adr/, but .actual/rules/ holds no rule files, so no plan or diff is checked against those decisions."
  ask="This does not need to interrupt the task in progress. Mention it once, at the end of your next reply, and ask the user whether they want it. Run nothing unless they say yes, and after a no, don't offer it again this session."
  case "$state" in
    no-cli)
      printf '%s\n\n%s\n\n%s\n' "${lead} The actual CLI writes a rule file for each accepted, normalized ADR there, and it isn't installed." \
        "$ask" "$(install_advice). Then check with: actual adr --help (it should name refresh)."
      ;;
    unsupported)
      printf '%s\n\n%s\n\n%s.\n' "${lead} Writing them needs actual ${MIN_CLI_VERSION} or newer${installed:+ (you have ${installed})}." \
        "$ask" "$(upgrade_advice). Then check with: actual adr --help (it should name refresh)"
      ;;
    *)
      cat <<EOF
${lead}
Signed out, a file gets a rule file once it is accepted and \`actual adr check\`
passes it, and that check names what each file still needs. Signed in, the
CLI adds this repository to Actual AI by itself if it isn't there yet and
shares those decisions with the user's team, and the checks then follow them;
nobody needs to connect anything. Mention this to the user once, at a natural pause, and change none of
those files without their yes.
EOF
      if [ "$state" = off ]; then
        cat <<'EOF'

ACTUAL_ADR_REFRESH=off keeps this plugin's hooks from writing rule files;
`actual adr refresh` writes them when it is run by hand.
EOF
      fi
      ;;
  esac
}

# The message of a call that exited VERSION_BLOCK_EXIT, from its stderr file
# $1: the CLI's own line, which says what to run (its last non-empty line, cut
# to 300 characters, control characters dropped), without the telemetry debug
# line (take_telemetry_debug_line; called in a subshell, so the caller's own
# TELEMETRY_DEBUG_LINE is left as it was).
version_refusal() {
  local msg="" line
  take_telemetry_debug_line "$1"
  # The last non-empty line: a warning the CLI logs first is not the refusal.
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line//[[:cntrl:]]/}
    line=${line#"${line%%[![:space:]]*}"}
    [ -n "$line" ] && msg=$line
  done <"$1" 2>/dev/null
  msg=${msg%"${msg##*[![:space:]]}"}
  msg=${msg:0:300}
  [ -n "$msg" ] || msg='The actual CLI refused to run with this Actual plugin. Run "actual self-update" and "actual plugin update", then start a new session.'
  printf '%s' "$msg"
}

# What the agent reads when a block lands mid-turn: it relays the message, and
# leaves a machine-wide install or upgrade to the user.
version_block_for_agent() {
  printf 'Actual governance is not running in this repository. Tell the user: %s Do not run an install or upgrade command unless the user asks you to.' "$1"
}

# Print the block for event $1 (UserPromptSubmit, PreToolUse, Stop or
# SessionStart) with message $2, in the shape both Claude Code and Codex read.
# $3 is the hook envelope, which a Stop needs.
#   UserPromptSubmit  the prompt is not processed, and the user sees why.
#   PreToolUse        the tool call is denied.
#   Stop              the turn continues once so the agent tells the user;
#                     when this Stop already follows one a hook forced
#                     (stop_hook_active), only the user is told, so it cannot
#                     loop.
#   SessionStart      the user sees it before typing anything; the first
#                     prompt is then blocked with the same message.
emit_version_block() {
  local msg s
  msg=$(json_escape "$2")
  case "$1" in
    UserPromptSubmit) printf '{"decision":"block","reason":"%s"}\n' "$msg" ;;
    PreToolUse)
      printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' \
        "$(json_escape "$(version_block_for_agent "$2")")"
      ;;
    Stop)
      if is_stop_hook_active "${3:-}"; then
        emit_stop_notice_raw "$msg"
      else
        emit_stop_block_with_notice_raw "$(json_escape "$(version_block_for_agent "$2")")" "$msg"
      fi
      ;;
    SessionStart) emit_stop_notice_raw "$msg" ;;
  esac
}

# --- Settings ---

# True when $1 is a whole number written in plain digits, which is what the CLI's
# count flags accept. Used to vet ACTUAL_RULES_BRIEF_* before passing it on.
is_count() {
  case "$1" in
    ''|*[!0-9]*) return 1 ;;
  esac
  return 0
}

# True when $1 is a decimal number, sign optional: what `--min-score` accepts.
is_score() {
  local re='^-?[0-9]+(\.[0-9]+)?$'
  [[ $1 =~ $re ]]
}

# --- JSON writing ---

# Escape a string for use inside a JSON string literal. Pure parameter expansion,
# no subprocesses. Order matters: backslashes first.
json_escape() {
  local s="$1"
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\t'/\\t}
  s=${s//$'\r'/\\r}
  s=${s//$'\n'/\\n}
  printf '%s' "$s"
}

# True when a JSON object names permissionDecision:deny. Whitespace-insensitive so
# pretty-printed CLI output is still caught. A substring match, not a parse -- so
# plan-gate.sh forwards a verdict only when this recognizes it, never on the absence
# of some other shape. JSON lets any character be spelled as a \uXXXX escape, which
# defeats a literal-bytes match; an escaped "allow" that this function fails to
# recognize as deny is therefore refused (advisory, no decision), not forwarded.
# That asymmetry is deliberate: the failure mode of this match landing wrong must be
# fail-safe, and "no decision" is always safe here.
is_deny_decision() {
  local s="$1"
  s=${s// /}
  s=${s//$'\n'/}
  s=${s//$'\t'/}
  s=${s//$'\r'/}
  [ "${s#*\"permissionDecision\":\"deny\"}" != "$s" ]
}

# True when a JSON object names a systemMessage field at all (any value). Used
# together with has_permission_decision below to allowlist a second shape
# plan-gate.sh may forward: a bare notice, such as partial-coverage or
# round-limit disclosure, that carries no permission decision of any kind.
has_system_message() {
  local s="$1"
  s=${s// /}
  s=${s//$'\n'/}
  s=${s//$'\t'/}
  s=${s//$'\r'/}
  [ "${s#*\"systemMessage\":}" != "$s" ]
}

# True when a JSON object names a permissionDecision field at all, regardless of
# its value. Deliberately broader than is_deny_decision: a verdict that carries
# any permissionDecision -- deny (already forwarded on its own), allow, or an
# escaped/unrecognized value -- must never additionally be forwarded as a bare
# notice. Fail-safe means the notice path requires proven absence of this field,
# not merely a failed match against "allow" or "deny".
has_permission_decision() {
  # C locale for the three substitutions below. In a UTF-8 locale bash walks
  # the string by character, and on stock macOS bash 3.2 that cost a median
  # 0.98s of CPU and 1.38s of wall time on a 3,508-byte brief -- against this
  # hook's 2-second timeout, which 2 of 12 runs under load exceeded. A
  # cancelled brief is not merely late: the CLI records its decisions in
  # session memory before returning, so a later read of the same file is
  # deduped against a brief the agent never saw. C locale makes it 0.19s.
  local LC_ALL=C
  local s="$1"
  s=${s// /}
  s=${s//$'\n'/}
  s=${s//$'\t'/}
  s=${s//$'\r'/}
  [ "${s#*\"permissionDecision\":}" != "$s" ]
}

# True when the payload contains a \uXXXX escape anywhere. JSON permits spelling any
# character this way, which is exactly what defeats the literal-bytes matching above:
# a payload can decode to "permissionDecision":"allow" while never containing those
# literal bytes (escape the key, the value, or both) -- and, on a duplicate key,
# whichever decoder reads it last wins, so an escaped duplicate can silently override
# even a literal "deny". Neither is_deny_decision's nor has_permission_decision's
# match can be trusted against such a payload, so plan-gate.sh must gate both the
# deny and the notice branch on this, not treat a failed literal match as proof of
# anything.
#
# Escaped backslash pairs (\\) are dropped first, left to right, the same way a
# JSON decoder tokenizes them: a deny reason quoting source code that contains a
# é-style literal arrives as \\u00e9, which decodes to a backslash followed
# by plain text, not an escape. Without this, such a deny would be refused as
# uninterpretable and the turn would end unblocked. An escaped backslash followed
# by a real escape (\\p) still leaves the p behind to be caught.
has_unicode_escape() {
  # C locale, as above: see has_permission_decision.
  local LC_ALL=C
  local s="$1"
  s=${s// /}
  s=${s//$'\n'/}
  s=${s//$'\t'/}
  s=${s//$'\r'/}
  s=${s//\\\\/}
  case "$s" in
    *'\u'[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]*) return 0 ;;
  esac
  return 1
}

# True when the payload names permissionDecision twice in plain bytes, with no
# escape needed. A decoder resolving duplicate keys last-wins (as Claude Code's
# does) reads whichever value comes last, so a literal "deny" followed by a
# second, literal permissionDecision key decodes to that second value even
# though is_deny_decision's literal-bytes match is satisfied by the first
# occurrence alone. has_unicode_escape does not catch this -- nothing here is
# escaped -- so check for the duplicate explicitly, on the same fail-safe
# footing: cut at the first permissionDecision key and look for a second.
has_duplicate_permission_decision() {
  # C locale, as above: see has_permission_decision.
  local LC_ALL=C
  local s="$1"
  s=${s// /}
  s=${s//$'\n'/}
  s=${s//$'\t'/}
  s=${s//$'\r'/}
  local rest="${s#*\"permissionDecision\":}"
  [ "$rest" = "$s" ] && return 1
  [ "${rest#*\"permissionDecision\":}" != "$rest" ]
}

# Advisory for a PreToolUse hook that is NOT making a permission decision.
#
# Deliberately emits no `permissionDecision`. Per the hook protocol a hook "can deny
# the call, but staying silent doesn't approve it" -- so omitting the field leaves the
# normal permission flow intact. A conforming plan must stay silent on that field;
# only `deny` (or exit 2) may block.
#
# `allow` is never correct on this gate, because it is a grant: a gate has no business
# approving a plan on the user's behalf. Measured on Claude Code 2.1.231, an `allow`
# here does NOT in fact bypass the plan-approval dialog -- Claude Code logs "Hook
# returned 'allow' for ExitPlanMode, but ask rule/safety check requires full
# permission pipeline" and prompts the user anyway. That upstream safety check is
# undocumented, so this wrapper drops an `allow` verdict rather than depending on it.
#
# systemMessage is emitted both top level and inside hookSpecificOutput because its
# documented location has moved between versions; unknown fields are ignored.
#
# Codex ignores nothing: an unknown key, the nested systemMessage included, fails
# the hook run. There the notice is the bare top-level systemMessage, the shape
# every Codex event accepts, so it serves plan-gate.sh's Stop registration too.
emit_pretooluse_notice() {
  local msg
  msg=$(json_escape "$1")
  if is_codex_host; then
    printf '{"systemMessage":"%s"}\n' "$msg"
    return 0
  fi
  printf '{"systemMessage":"%s","hookSpecificOutput":{"hookEventName":"PreToolUse","systemMessage":"%s"}}\n' \
    "$msg" "$msg"
}

# Valid on both hosts as it is. $2, when given, is more context that is already
# JSON-string-escaped (adr_refresh_news) and follows the text; either one may be
# empty. $3, when given, is a line shown to the user (`systemMessage`).
emit_sessionstart_context() {
  local text more="${2:-}" shown="${3:-}"
  text=$(json_escape "$1")
  if [ -n "$text" ] && [ -n "$more" ]; then
    text="${text}\\n\\n${more}"
  else
    text="${text}${more}"
  fi
  if [ -n "$shown" ]; then
    printf '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"},"systemMessage":"%s"}\n' "$text" "$(json_escape "$shown")"
  else
    printf '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$text"
  fi
}

# Context the agent reads with the user's prompt, from turn-start.sh: $1 is
# already JSON-string-escaped. Codex takes the same shape, which is the one its
# CLI replies in (forward_codex_reply's context).
emit_prompt_context_raw() {
  printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"%s"}}\n' "$1"
}

# Whether the span of $1 after the prefix $2, up to a closing suffix of $3
# characters, is one JSON string: once the escape pairs a decoder would consume
# are dropped (backslash pairs first, then escaped quotes), no quote is left
# over, because a leftover quote can only end the string and mean structure
# follows. C locale, as the guards above run: the substitutions walk the whole
# reply, and under a UTF-8 locale on bash 3.2 that costs about ten times as much.
# UTF-8 continuation bytes never equal a backslash or a quote, so the answer is
# the same.
is_single_json_string() {
  local LC_ALL=C
  local body=${1#"$2"}
  body=${body:0:$((${#body} - $3))}
  body=${body//\\\\/}
  body=${body//\\\"/}
  case "$body" in
    *'"'*) return 1 ;;
  esac
  return 0
}

# Forward a Codex-mode reply from the CLI ($1) when it is exactly one of the
# shapes $2 allows, and print nothing otherwise:
#
#   block   {"decision":"block","reason":"..."}   a Stop that sends the agent back
#   block-notice  the same plus "systemMessage":"..." after the reason: the
#                 ADR question on a round that would otherwise only show the
#                 user that notice
#   notice  {"systemMessage":"..."}               a line shown to the user
#   stop    {"continue":false,"stopReason":"..."} end the turn, or keep a prompt
#                                                 from the model, and tell the
#                                                 user why (--codex-ask, and a
#                                                 typed override)
#   context {"hookSpecificOutput":{"hookEventName":"UserPromptSubmit",
#            "additionalContext":"..."}}          what the agent reads with the
#                                                 user's message
#   post-context  the same with "PostToolUse"     the agent's next step after
#                                                 the user answered a picker
#
# The Claude Code gates match a verdict by substrings, because Claude Code's
# replies carry a nested hookSpecificOutput whose key order they cannot pin.
# The CLI's Codex replies are flat, so this pins the whole object instead: the
# exact prefix, the exact suffix, and a single JSON string between them. Any
# added key, a permissionDecision, a second decision or garbage fails all three.
# A \uXXXX escape is refused as in the Claude Code gates, and said so: the
# reply could not be read, so the turn was not checked. Returns 0 when it
# printed something and 1 when it stayed silent.
forward_codex_reply() {
  local reply="$1" allowed="$2" trimmed prefix kind=""
  trimmed=${reply#"${reply%%[![:space:]]*}"}
  trimmed=${trimmed%"${trimmed##*[![:space:]]}"}
  [ -n "$trimmed" ] || return 1

  local suffix_len=2
  case "$trimmed" in
    '{"decision":"block","reason":"'*'","systemMessage":"'*'"}')
      forward_codex_block_notice "$trimmed" "$allowed"
      return ;;
    '{"decision":"block","reason":"'*'"}') kind=block prefix='{"decision":"block","reason":"' ;;
    '{"systemMessage":"'*'"}') kind=notice prefix='{"systemMessage":"' ;;
    '{"continue":false,"stopReason":"'*'"}') kind=stop prefix='{"continue":false,"stopReason":"' ;;
    '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"'*'"}}')
      kind=context suffix_len=3
      prefix='{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"' ;;
    '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"'*'"}}')
      kind=post-context suffix_len=3
      prefix='{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"' ;;
    *) return 1 ;;
  esac
  case " $allowed " in *" $kind "*) ;; *) return 1 ;; esac
  # The prefix and the closing `"}` must not overlap: `{"systemMessage":"}` is
  # not a string at all.
  [ "${#trimmed}" -ge $((${#prefix} + suffix_len)) ] || return 1
  is_single_json_string "$trimmed" "$prefix" "$suffix_len" || return 1
  # A stop or context with nothing to say is not one the CLI writes.
  [ "${#trimmed}" -gt $((${#prefix} + suffix_len)) ] || [ "$kind" = block ] || return 1

  if has_unicode_escape "$trimmed"; then
    emit_stop_notice "Actual governance received a reply it could not safely interpret (it contained an escaped character sequence); this turn was not checked against .actual/rules/."
    return 0
  fi
  # Codex requires a reason on block; an empty one would fail the hook run and
  # let the turn end.
  if [ "$trimmed" = '{"decision":"block","reason":""}' ]; then
    emit_stop_block "Actual governance blocked this turn, but its reason could not be read. Revise the work so it conforms to .actual/rules/."
    return 0
  fi
  printf '%s\n' "$trimmed"
}

# forward_codex_reply's block-notice kind. Inside a JSON string every quote is
# escaped, so `","systemMessage":"` can only be the boundary between the two
# values; each side must then be one non-empty JSON string that does not end in
# a lone backslash, which would escape the quote that closes it.
forward_codex_block_notice() {
  local trimmed="$1" allowed="$2" LC_ALL=C
  case " $allowed " in *" block-notice "*) ;; *) return 1 ;; esac
  local inner=${trimmed#'{"decision":"block","reason":"'}
  inner=${inner%'"}'}
  local reason=${inner%%'","systemMessage":"'*}
  local message=${inner#*'","systemMessage":"'}
  [ -n "$reason" ] && [ -n "$message" ] || return 1
  is_single_json_string "$reason" "" 0 && is_single_json_string "$message" "" 0 || return 1
  local part
  for part in "${reason//\\\\/}" "${message//\\\\/}"; do
    case "$part" in *\\) return 1 ;; esac
  done
  if has_unicode_escape "$trimmed"; then
    emit_stop_notice "Actual governance received a reply it could not safely interpret (it contained an escaped character sequence); this turn was not checked against .actual/rules/."
    return 0
  fi
  printf '%s\n' "$trimmed"
}

# The flags that make a Codex gate put the choice to the user (revise or
# override), the way Claude Code's override dialog does, instead of sending the
# agent straight back: --codex-ask ends the turn with the choices as text, and
# --codex-picker has the agent show them as a picker wherever it can
# (request_user_input). Printed space-separated, for the caller to split. Left
# out, so a conflict sends the agent back as before, for an unattended run
# (nobody to ask; ACTUAL_UNATTENDED=on) and when ACTUAL_OVERRIDE_DIALOG=off,
# the switch that turns the dialog off in Claude Code. ACTUAL_CODEX_PICKER=off
# keeps the text alone.
codex_ask_flag() {
  unattended_on && return 0
  [ "${ACTUAL_OVERRIDE_DIALOG:-on}" = "off" ] && return 0
  if [ "${ACTUAL_CODEX_PICKER:-on}" = "off" ]; then
    printf '%s' --codex-ask
  else
    printf '%s' "--codex-ask --codex-picker"
  fi
}

# The flag that turns off a gate's stage-2 rank. A CLI that ranks in a hook
# scores the candidate rules before its judge, whenever its first pass finds
# more than it keeps, inside a 35-second deadline. ACTUAL_GATE_RANK=off leaves
# the judge as the gate's only model call, to save that time and the model
# quota. Every CLI the gates support takes --no-rank, and one too old to rank
# in a hook never does there anyway.
rank_flag() {
  [ "${ACTUAL_GATE_RANK:-on}" = "off" ] && printf '%s' --no-rank
  return 0
}

# --- Stop hook output (impl-gate.sh) ---
#
# Stop's decision control is NOT hookSpecificOutput.permissionDecision -- it is
# a top-level `decision`/`reason` pair, `{"decision":"block","reason":"..."}`,
# verified against https://code.claude.com/docs/en/hooks (Stop decision
# control), not assumed from the PreToolUse/ExitPlanMode precedent these
# PreToolUse emitters above were verified against. `actual impl-check
# --claude-hook` reuses plan-check's own JSON renderer, which always emits a
# PreToolUse-shaped hookSpecificOutput regardless of which Claude Code event is
# asking -- forwarded verbatim to Stop, that shape carries no `decision` field
# at all, so Claude Code would silently ignore it and let the turn end. Every
# function below therefore re-renders rather than forwards.

# Extract the value of the first "<field>" string in a JSON document, as a
# quote-aware byte scan -- never a JSON parse, matching this library's
# dependency-hygiene constraint (see the file header). The returned value is
# still JSON-string-escaped exactly as it appeared in $1: callers that copy it
# into a *_raw emitter below must not run it through json_escape again, or
# they will double-escape it.
#
# Whitespace between the field name, the colon, and the opening quote is
# skipped (space, tab, CR, LF -- the same set is_deny_decision strips). A
# pretty-printed `"permissionDecisionReason": "..."`, or one with the colon on
# the next line, still yields the reason. Whitespace inside the value is kept.
# An occurrence of the field name that is not followed by that colon-quote
# shape is not a field (a shorter key that is only a prefix of a longer one,
# for example); the scan resumes after it.
#
# Callers MUST gate this on has_unicode_escape/has_duplicate_permission_decision
# returning false first (impl-gate.sh always does, via render_stop_verdict):
# a \uXXXX escape spells a literal double-quote a byte scan cannot see, so
# this function's quote-termination logic can only be trusted once those
# checks have ruled that out. Prints nothing and fails (exit 1) when the
# field is absent or its value is not a terminated string.
extract_json_string_field() {
  # Bytes, not characters: the quotes and backslashes it looks for are ASCII,
  # and a substring in a UTF-8 locale walks the string from its start.
  local LC_ALL=C s="$1" field="$2" key rest before c i len found_colon found_quote line piece tail off
  local -a pieces
  key="\"${field}\""

  while :; do
    # Linear, unlike ${s#*"$key"}: see json_string_array_items.
    before="${s%%"$key"*}"
    [ "$before" = "$s" ] && return 1
    rest="${s:${#before}+${#key}}"
    # Resume here if this occurrence is not a field, so a prefix of a longer
    # key cannot hide a later real one.
    s="$rest"

    i=0
    len=${#rest}
    found_colon=0
    while [ "$i" -lt "$len" ]; do
      c="${rest:$i:1}"
      case "$c" in
        ' '|$'\t'|$'\n'|$'\r') i=$((i + 1)) ;;
        ':') found_colon=1; i=$((i + 1)); break ;;
        *) break ;;
      esac
    done
    [ "$found_colon" -eq 1 ] || continue

    found_quote=0
    while [ "$i" -lt "$len" ]; do
      c="${rest:$i:1}"
      case "$c" in
        ' '|$'\t'|$'\n'|$'\r') i=$((i + 1)) ;;
        '"') found_quote=1; i=$((i + 1)); break ;;
        *) break ;;
      esac
    done
    [ "$found_quote" -eq 1 ] || continue

    # The value ends at the first quote no backslash escapes. A JSON string
    # holds no raw newline, so it lies within the line it starts on: split
    # that line at its quotes once, then count backslashes at the end of each
    # piece, so the work is linear. Walking it byte by byte with
    # ${rest:$i:1} took 13 s on the 80 KB message of a refresh that lists
    # hundreds of files. (A backslash always introduces a single-char escape
    # here -- \uXXXX is excluded by the caller-side gate above -- so a quote
    # after an odd run of backslashes is escaped, and after an even one isn't.)
    rest="${rest:$i}"
    IFS= read -r line <<<"$rest" || [ -n "$line" ] || return 1
    IFS='"' read -r -a pieces <<<"$line"
    [ "${#pieces[@]}" -gt 0 ] || pieces=("")
    off=0
    for piece in "${pieces[@]}"; do
      off=$((off + ${#piece}))
      # The line's last piece ends the line, not at a quote.
      [ "$off" -lt "${#line}" ] || return 1
      tail=0
      while [ "${piece: -1}" = '\' ]; do
        tail=$((tail + 1))
        piece="${piece%?}"
      done
      if [ $((tail % 2)) = 0 ]; then
        printf '%s' "${line:0:off}"
        return 0
      fi
      off=$((off + 1))
    done
    return 1
  done
}

# Stop's one blocking shape: top-level decision:"block" with a required
# reason (see the section comment above for why this differs from
# emit_pretooluse_notice's shape). $1 has already been extracted from another
# JSON document's string value via extract_json_string_field and is therefore
# already valid JSON-string-escaped bytes -- running it through json_escape
# here would double-escape it. A script-composed reason goes through
# emit_stop_block instead, which escapes first.
emit_stop_block_raw() {
  printf '{"decision":"block","reason":"%s"}\n' "$1"
}

# emit_stop_block_raw with $2, also already JSON-string-escaped, as the
# user-facing systemMessage beside the block.
emit_stop_block_with_notice_raw() {
  printf '{"decision":"block","reason":"%s","systemMessage":"%s"}\n' "$1" "$2"
}

# Same shape as emit_stop_block_raw, for a reason this script composed rather
# than extracted. json_escape runs first so a quote or newline in $1 cannot
# break the emitted object.
emit_stop_block() {
  emit_stop_block_raw "$(json_escape "$1")"
}

# Advisory for a Stop hook that must NOT force continuation. Stop's only two
# channels that reach Claude -- decision:"block" and
# hookSpecificOutput.additionalContext -- both force continuation ("the same
# loop protections as decision: block", per the docs); neither is safe for a
# fail-open notice that must let the turn end normally. So this emits a plain,
# user-facing systemMessage and nothing else.
emit_stop_notice() {
  printf '{"systemMessage":"%s"}\n' "$(json_escape "$1")"
}

# Same shape, but $1 is already JSON-string-escaped (see emit_stop_block_raw).
emit_stop_notice_raw() {
  printf '{"systemMessage":"%s"}\n' "$1"
}

# --- The override command a denial names ---

# The command as the user types it in Claude Code, which registers a plugin's
# commands under the plugin's name.
OVERRIDE_COMMAND='/actual:override'

# Print the Claude Code verdict or reason $1 with the command the CLI's denial
# tells the user to type shown as OVERRIDE_COMMAND. The CLI prints the bare
# `/override` from 0.19.0, older than MIN_CLI_VERSION.
#
# Only the CLI's own sentence changes: the last "Tell the user they can type"
# in $1, through its "(see `actual check-override --help`)." The rule lines
# before it quote the plan or the diff, which the agent writes, and a path such
# as hooks/override-dialog.js holds `/override`. Inside the sentence a name
# changes only where a backquote opens it. Fixed strings, cut and joined by
# prefix and suffix removal as in emit_with_telemetry_debug, since a
# replacement string's quotes and `&` read differently across bash 3.2 and 5.2.
# JSON escapes nothing in the sentence, so $1 may be the raw verdict; callers
# pass one only after the allowlist above has accepted it. C locale, as the
# guards above run, for speed on bash 3.2: the patterns are ASCII, and the
# plan's UTF-8 passes through byte for byte.
show_override_command() {
  local LC_ALL=C
  local s="$1" start='Tell the user they can type `' end='(see `actual check-override --help`).'
  local head rest sentence from to out
  head=${s%"$start"*}
  rest=${s#"$head"}
  if [ "$head" = "$s" ] || [ "${rest#*"$end"}" = "$rest" ]; then
    printf '%s' "$s"
    return 0
  fi
  sentence="${rest%%"$end"*}${end}"
  rest=${rest#*"$end"}
  from='`/override '
  to="\`${OVERRIDE_COMMAND} "
  out=""
  while [ "${sentence#*"$from"}" != "$sentence" ]; do
    out="${out}${sentence%%"$from"*}${to}"
    sentence=${sentence#*"$from"}
  done
  sentence="${out}${sentence}"
  printf '%s%s%s' "$head" "$sentence" "$rest"
}

# Classify and re-render `actual impl-check --claude-hook`'s PreToolUse-shaped
# stdout ($1) into Stop's own JSON contract, printing the result (or nothing)
# to stdout. Mirrors the allowlist plan-gate.sh applies inline to its own
# verdict -- see that script's comments for the full rationale -- but ends in
# a re-render instead of a forward. A recognized deny always blocks: the
# extracted reason when the scan can read it, otherwise a fixed reason. A deny
# must not degrade to a notice, which would let the turn end. A deny that also
# carries a top-level systemMessage (the CLI's ADR question asked on a round
# that would otherwise have shown only a notice) keeps that notice beside the
# block, so the user still sees it.
render_stop_verdict() {
  local verdict="$1" trimmed reason message

  trimmed=${verdict#"${verdict%%[![:space:]]*}"}
  trimmed=${trimmed%"${trimmed##*[![:space:]]}"}

  if [ "${trimmed#\{}" != "$trimmed" ] && [ "${trimmed%\}}" != "$trimmed" ]; then
    if has_unicode_escape "$trimmed" || has_duplicate_permission_decision "$trimmed"; then
      emit_stop_notice \
        "Actual implementation governance received a verdict it could not safely interpret (it contained an escaped character sequence or a duplicate permissionDecision key); this turn's diff was not checked against .actual/rules/."
    elif is_deny_decision "$trimmed"; then
      reason=$(extract_json_string_field "$verdict" "permissionDecisionReason") || reason=""
      if [ -n "$reason" ]; then
        reason=$(show_override_command "$reason")
        if has_system_message "$trimmed" \
           && message=$(extract_json_string_field "$verdict" "systemMessage") \
           && [ -n "$message" ]; then
          emit_stop_block_with_notice_raw "$reason" "$message"
        else
          emit_stop_block_raw "$reason"
        fi
      else
        # Missing, empty, or not a string. Stop requires a reason on block;
        # an empty one fails schema validation and the turn would end.
        emit_stop_block \
          "Actual implementation governance denied this diff, but the verdict reason could not be read. Revise the diff so it conforms to .actual/rules/."
      fi
    elif has_system_message "$trimmed" && ! has_permission_decision "$trimmed"; then
      message=$(extract_json_string_field "$verdict" "systemMessage") || message=""
      [ -n "$message" ] && emit_stop_notice_raw "$message"
    fi
  fi
}

# --- Telemetry debug mode (ACTUAL_TELEMETRY_DEBUG) ---
#
# With ACTUAL_TELEMETRY_DEBUG on, a CLI run that records a telemetry event prints
# one stderr line naming the local log it wrote: `telemetry debug: <id> -> <path>`.
# The gate hooks show that line to the user in the systemMessage they emit.

# The line, once take_telemetry_debug_line has found it.
TELEMETRY_DEBUG_LINE=""

# Move the debug line out of the CLI's stderr file $1 into TELEMETRY_DEBUG_LINE,
# so every check that reads the file, and the exit-2 reason Claude reads, sees
# what it saw before. A file with no such line is left untouched.
take_telemetry_debug_line() {
  local file="$1" pattern='^telemetry debug: [A-Za-z0-9_-]+ -> '
  TELEMETRY_DEBUG_LINE=""
  case "${ACTUAL_TELEMETRY_DEBUG:-}" in ''|0|false) return 0 ;; esac
  TELEMETRY_DEBUG_LINE=$(grep -m1 -E "$pattern" "$file" 2>/dev/null) || return 0
  grep -v -E "$pattern" "$file" >"${file}.rest" 2>/dev/null
  mv -f "${file}.rest" "$file" 2>/dev/null || true
}

# Print the JSON object $1 a hook would emit, with TELEMETRY_DEBUG_LINE appended
# to its systemMessage, or added as one when it has none. With $1 empty, print the
# line alone as a notice in the shape of event $2 (pretooluse, or stop for Stop
# and PostToolUse, whose notice is a bare systemMessage). With no line, print $1
# unchanged. $1 holds no \uXXXX escape: the hooks call this only on output they
# composed or that passed has_unicode_escape.
emit_with_telemetry_debug() {
  local out="$1" kind="$2" line message rest from to done=""
  if [ -z "$TELEMETRY_DEBUG_LINE" ]; then
    [ -n "$out" ] && printf '%s\n' "$out"
    return 0
  fi
  if [ -z "$out" ]; then
    case "$kind" in
      pretooluse) emit_pretooluse_notice "$TELEMETRY_DEBUG_LINE" ;;
      *) emit_stop_notice "$TELEMETRY_DEBUG_LINE" ;;
    esac
    return 0
  fi
  line=$(json_escape "$TELEMETRY_DEBUG_LINE")
  # Every compact copy of the message gets the line: PreToolUse notices carry two.
  # Prefix and suffix removal, since a replacement string's quotes and `&` read
  # differently across bash 3.2 and 5.2.
  if message=$(extract_json_string_field "$out" "systemMessage"); then
    from="\"systemMessage\":\"${message}\""
    to="\"systemMessage\":\"${message}\\n${line}\""
    rest="$out"
    while [ "${rest#*"$from"}" != "$rest" ]; do
      done="${done}${rest%%"$from"*}${to}"
      rest="${rest#*"$from"}"
    done
    if [ -n "$done" ]; then
      printf '%s\n' "${done}${rest}"
      return 0
    fi
  fi
  rest=${out#*\{}
  case "${rest#"${rest%%[![:space:]]*}"}" in
    \}*) printf '{"systemMessage":"%s"%s\n' "$line" "$rest" ;;
    *) printf '{"systemMessage":"%s",%s\n' "$line" "$rest" ;;
  esac
}

# --- PermissionRequest output (plan-approval.sh) ---

# True when unattended mode is on: ACTUAL_UNATTENDED=on, or, with the variable
# unset, the plugin's `unattended` row under /plugin, which Claude Code exports
# to every hook as CLAUDE_PLUGIN_OPTION_UNATTENDED. The variable wins over the
# row in both directions, as it does for every other setting. Off by default.
unattended_on() {
  case "${ACTUAL_UNATTENDED:-}" in
    on) return 0 ;;
    off) return 1 ;;
  esac
  [ "${CLAUDE_PLUGIN_OPTION_UNATTENDED:-}" = "true" ]
}

# Print the raw JSON text of member $2's value in the JSON object $1, and fail
# when $1 is not an object or has no such member at its top level. Like
# extract_json_string_field, a quote-aware byte scan rather than a parse: it
# finds where the value starts and ends and never decodes it, so the text comes
# back exactly as it appeared, escapes included, and a nested object is still
# valid JSON. A member name spelled with an escape doesn't match, and a
# duplicate name returns its first value. Neither occurs in the envelopes Claude
# Code writes; both fail safe here, as "member not found".
#
# A plan can run to hundreds of kilobytes, and bash rereads the whole string for
# every ${s:i:1} or pattern removal on it, so a byte-at-a-time walk is quadratic.
# Instead $1 is split once on double quotes, by word splitting, which runs in C.
# The pieces alternate between structure and string content, except where a
# quote is escaped: a piece ending in an odd number of backslashes. Only the short
# structure pieces are walked byte by byte; string content is only checked for
# the backslashes at its end.
json_member_value() {
  local LC_ALL=C IFS='"'
  local name="$2" glob_was_off=0
  case $- in *f*) glob_was_off=1 ;; esac
  set -f
  local -a p
  p=($1)
  [ "$glob_was_off" -eq 1 ] || set +f

  # expect, at the top level: open, key, colon, value, then comma; nested or
  # literal while a value is being crossed.
  local n=${#p[@]} k=0 j len c piece bs depth=0 expect=open in_str=0
  local key="" key_from=0 value_from=0 value_at=0
  while [ "$k" -lt "$n" ]; do
    piece=${p[$k]}
    len=${#piece}
    if [ "$in_str" -eq 1 ]; then
      # String content. The quote after it is escaped when the piece ends in an
      # odd number of backslashes, and then the string goes on.
      bs=0
      while [ "$bs" -lt "$len" ] && [ "${piece:$((len - bs - 1)):1}" = '\' ]; do
        bs=$((bs + 1))
      done
      if [ $((bs % 2)) -eq 0 ]; then
        in_str=0
        if [ "$depth" -eq 1 ] && [ "$expect" = key ]; then
          key=$(_json_join_pieces "$key_from" "$k")
          expect=colon
        elif [ "$depth" -eq 1 ] && [ "$expect" = value ]; then
          if [ "$key" = "$name" ]; then
            printf '"%s"' "$(_json_join_pieces "$value_from" "$k")"
            return 0
          fi
          expect=comma
        fi
      fi
      k=$((k + 1))
      continue
    fi

    # Structure between strings: brackets, colons, commas, white space and bare
    # literals.
    j=0
    while [ "$j" -lt "$len" ]; do
      c=${piece:$j:1}
      if [ "$expect" = literal ]; then
        case "$c" in
          ' '|$'\t'|$'\n'|$'\r'|','|'}'|']')
            if [ "$key" = "$name" ]; then
              printf '%s' "${piece:$value_at:$((j - value_at))}"
              return 0
            fi
            expect=comma
            ;;
          *) j=$((j + 1)); continue ;;
        esac
      fi
      case "$c" in
        ' '|$'\t'|$'\n'|$'\r') ;;
        '{'|'[')
          if [ "$depth" -eq 0 ]; then
            [ "$c" = '{' ] && [ "$expect" = open ] || return 1
            expect=key
          elif [ "$depth" -eq 1 ]; then
            [ "$expect" = value ] || return 1
            value_from=$k value_at=$j expect=nested
          fi
          depth=$((depth + 1))
          ;;
        '}'|']')
          if [ "$depth" -eq 1 ]; then
            # The end of the object, after a member or at an empty one, without
            # the member.
            return 1
          fi
          depth=$((depth - 1))
          if [ "$depth" -eq 1 ]; then
            if [ "$key" = "$name" ]; then
              _json_print_span "$value_from" "$value_at" "$k" "$j"
              return 0
            fi
            expect=comma
          fi
          ;;
        ':')
          if [ "$depth" -eq 1 ]; then
            [ "$expect" = colon ] || return 1
            expect=value
          fi
          ;;
        ',')
          if [ "$depth" -eq 1 ]; then
            [ "$expect" = comma ] || return 1
            expect=key
          fi
          ;;
        *)
          if [ "$depth" -eq 1 ]; then
            [ "$expect" = value ] || return 1
            value_at=$j expect=literal
          elif [ "$depth" -eq 0 ]; then
            return 1
          fi
          ;;
      esac
      j=$((j + 1))
    done

    # A quote follows every piece but the last, and opens a string. At the top
    # level only a key or a value may start there.
    [ "$k" -lt $((n - 1)) ] || return 1
    case "$depth:$expect" in
      1:key) key_from=$((k + 1)) ;;
      1:value) value_from=$((k + 1)) ;;
      0:*|1:*) return 1 ;;
    esac
    in_str=1
    k=$((k + 1))
  done
  return 1
}

# The text of pieces $1 through $2 of json_member_value's array, with the
# quotes between them put back: everything inside one string. One printf per
# piece, because bash 3.2 turns an empty element of an array slice such as
# "${p[*]:1:3}" into a \177 byte.
_json_join_pieces() {
  local i=$1
  printf '%s' "${p[$i]}"
  while [ "$i" -lt "$2" ]; do
    i=$((i + 1))
    printf '"%s' "${p[$i]}"
  done
}

# The text from byte $2 of piece $1 through byte $4 of piece $3, quotes
# between pieces put back: one nested value of json_member_value's array.
_json_print_span() {
  local i=$1
  if [ "$1" -eq "$3" ]; then
    printf '%s' "${p[$1]:$2:$(($4 - $2 + 1))}"
    return 0
  fi
  printf '%s' "${p[$1]:$2}"
  while [ "$i" -lt $(($3 - 1)) ]; do
    i=$((i + 1))
    printf '"%s' "${p[$i]}"
  done
  printf '"%s' "${p[$3]:0:$(($4 + 1))}"
}

# The answer that approves a plan: allow, with updatedInput. Claude Code ignores
# an allow for ExitPlanMode that has no updatedInput and shows the dialog anyway,
# and updatedInput replaces the tool's whole input, so $1 is the request's own
# tool_input, as raw JSON text from json_member_value. It is already valid JSON
# and must not go through json_escape. Nothing else goes with it: Claude Code
# 2.1.287 and 2.1.322 show no systemMessage from this event, and the transcript
# already reads "Allowed by PermissionRequest hook".
emit_plan_approval() {
  printf '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow","updatedInput":%s}}}\n' "$1"
}

# --- The plugin's version, on every CLI call ---
#
# The CLI refuses a plugin older than it supports, so it has to know which one
# is calling. Exported once, here, so every `actual` any hook runs inherits it.
# Read from the manifest of the host running the hook, two levels above this
# file. A manifest that cannot be read leaves it unset, which the CLI treats as
# a plugin too old to say.
if is_codex_host; then
  _actual_manifest="${BASH_SOURCE[0]%/*}/../../.codex-plugin/plugin.json"
else
  _actual_manifest="${BASH_SOURCE[0]%/*}/../../.claude-plugin/plugin.json"
fi
# The first "version" key is the top-level one in both manifests; keep it so.
if { _actual_manifest=$(<"$_actual_manifest"); } 2>/dev/null \
   && _actual_manifest=$(extract_json_string_field "$_actual_manifest" version); then
  export ACTUAL_PLUGIN_VERSION="$_actual_manifest"
fi
unset _actual_manifest

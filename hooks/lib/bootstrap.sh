#!/usr/bin/env bash
# bootstrap.sh - Shared preflight helpers for the actual plan-stage governance hooks.
#
# Sourced by plan-gate.sh, plan-approval.sh, impl-gate.sh, report-use-allow.sh,
# rules-brief.sh, preflight.sh, turn-start.sh, session-end.sh, session-summary.sh
# and gate-answer.sh, under Claude Code and under Codex (see "Host" below). Its
# own writes are the capability cache and the refresh's kept news, both under
# ~/.cache/actual-skill (see have_adr_v2 and adr_refresh_keep_news); the CLI's
# refresh step writes .actual/rules/ itself (see adr_refresh_step).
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
# as they are; hooks/codex-hooks.json (Codex) runs every one with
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
#   - the text that asks the agent to offer an install names no Claude Code
#     tool (codex_phrasing);
#   - the CLI must name the codex-hook capability marker (have_codex_hook).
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

# True when a SessionStart envelope ($1) names source "startup": a session
# starting, rather than one resumed, cleared, compacted or forked. A substring
# match with whitespace dropped, like is_deny_decision, so nothing parses JSON.
# An envelope it cannot read counts as a later SessionStart, the gentler case.
is_session_startup() {
  local s="$1"
  s=${s// /}
  s=${s//$'\n'/}
  s=${s//$'\t'/}
  s=${s//$'\r'/}
  [ "${s#*\"source\":\"startup\"}" != "$s" ]
}

# --- CLI detection ---

have_actual() {
  command -v actual >/dev/null 2>&1
}

# The oldest CLI release this plugin supports. 0.8.0 is the first whose
# `session summary --json` returns the line the band above the prompt shows.
# Raise it in the change that starts relying on a newer release, along with
# plugin.json's version and the README's requirement.
MIN_CLI_VERSION=0.8.0

# The oldest release every check runs in full on. 0.7.0 added the
# UserPromptSubmit dispatch turn-start.sh needs, and without it the Stop check
# misses work committed during a turn. Below this version the upgrade offer
# interrupts the task when a session starts (min_version_interrupt). Raise it
# in the change that makes a check rely on a newer release.
GATES_MIN_CLI_VERSION=0.7.0

# Seconds each `actual` call preflight.sh makes may take: the budget the mod
# gives each of its own spawns (SPAWN_TIMEOUT_MS in register.js).
CLI_CALL_TIMEOUT=2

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
  out=$(mktemp "${TMPDIR:-/tmp}/actual-preflight.XXXXXX") || return 124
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

# True when plan-check exited 2 because this CLI build has no such subcommand.
# Used by the gate instead of a --help spawn: an unknown subcommand must fail
# open with upgrade guidance, not be treated as a deny (exit 2 fallback).
is_unrecognized_plan_check() {
  local err
  err=$(<"$1") || return 1
  case "$err" in
    *unrecognized\ subcommand*plan-check*) return 0 ;;
  esac
  return 1
}

# impl-check's own counterpart of is_unrecognized_plan_check.
is_unrecognized_impl_check() {
  local err
  err=$(<"$1") || return 1
  case "$err" in
    *unrecognized\ subcommand*impl-check*) return 0 ;;
  esac
  return 1
}

# True when a plan-check/impl-check exit 2 came from the CLI rejecting its own
# invocation (clap argument parsing: a bad ACTUAL_IMPL_CHECK_MAX_ROUNDS value,
# a version-skewed flag) rather than from a deny. Every clap error starts with
# "error: "; the CLI's deny reasons never do. Rejected before the judge ran, so
# no round limit ever breaks the loop -- the gates must fail open on this, not
# block. Check is_unrecognized_* first: that stderr also starts with "error: "
# but gets its own upgrade guidance.
is_cli_usage_error() {
  local err
  err=$(<"$1") || return 1
  case "$err" in
    'error: '*) return 0 ;;
  esac
  return 1
}

# impl-check's UserPromptSubmit dispatch (CLI 0.7.0) post-dates impl-check,
# and a CLI without it runs the whole check on that envelope instead of
# recording where the turn starts. The dispatch has no flag of its own, so this
# reads the help that documents it; no earlier release names the event there.
have_turn_start() {
  local help
  help=$(actual impl-check --help 2>/dev/null) || return 1
  case "$help" in
    *UserPromptSubmit*) return 0 ;;
  esac
  return 1
}

# The first CLI release that reads ADR header v2. User-facing text says it in one
# place; register.js repeats the number in its own OLD CLI line and must be kept
# in step by hand.
ADR_V2_MIN_CLI=0.9.0

# ADR header v2 (a YAML header at the top of a rule file) is read by the CLI, not
# by this plugin, and a CLI that predates it reads such a file as a flat v1
# document: wrong scope, wrong briefs, nothing said. There is no flag to probe, so
# like have_turn_start this reads the help that documents it. `rules brief --help`
# names the capability marker `adr-header-v2` (actual-cli 0.9.0, AK-962). The
# marker is an agreed literal, not a version comparison: it is true for exactly
# the builds that parse the header.
#
# The answer is a property of the installed binary, so it is cached on disk, keyed
# by the binary's absolute path, instead of re-spawning the CLI on every Read,
# prompt, Stop and plan exit of a v2 repository. An entry is valid only while it
# is newer than the binary (`-nt`, a builtin: a hit spawns nothing). That test
# cannot see a replacement that keeps an older mtime, which is what Homebrew does
# (it installs the release archive's build time). So `refresh` re-probes: preflight
# passes it at every SessionStart and turn-start at every prompt, which bounds a
# stale entry to one turn, and only a definite answer is stored. A cache that cannot be read or written is
# a miss, never an error: the probe runs and the hook proceeds.
#
# The same cache holds the Codex capability (have_codex_hook) and a CLI's lack of
# `adr refresh` (adr_refresh_step), each under a name of its own: $1 is that
# name, adr-v2 when omitted.
adr_v2_cache_file() {
  local bin
  bin=$(command -v actual) || return 1
  [ -n "$bin" ] || return 1
  # PATH may name a relative directory; two working directories would share a key.
  case "$bin" in /*) ;; *) bin="$PWD/${bin#./}" ;; esac
  cache_path "${1:-adr-v2}" "$bin"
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

# $1 = refresh skips the read and rewrites the entry. Returns 0 when the CLI names
# the marker, 1 when it does not or cannot be asked.
have_adr_v2() {
  have_cli_marker adr-v2 adr-header-v2 "${1:-}" rules brief --help
}

# The cached capability probe behind have_adr_v2 and have_codex_hook. $1 names the
# cache entry, $2 is the marker to find, $3 is refresh or empty, and the rest is
# the `actual` invocation whose output documents the marker.
have_cli_marker() {
  local name="$1" marker="$2" mode="$3" file bin help verdict
  shift 3
  file=$(adr_v2_cache_file "$name") || file=""
  if [ -n "$file" ] && [ "$mode" != refresh ]; then
    bin=$(command -v actual)
    if [ -f "$file" ] && [ "$file" -nt "$bin" ]; then
      verdict=
      IFS= read -r verdict <"$file" || true
      case "$verdict" in
        supported) return 0 ;;
        unsupported) return 1 ;;
      esac
    fi
  fi
  # No entry, or not a usable one. A failed spawn says nothing about the CLI, so
  # it is not stored.
  help=$(actual "$@" 2>/dev/null) || return 1
  case "$help" in
    *"$marker"*) verdict=supported ;;
    *) verdict=unsupported ;;
  esac
  [ -n "$file" ] && store_cli_verdict "$file" "$verdict"
  [ "$verdict" = supported ]
}

# True when the file opens with an ADR header v2, by the rule the CLI's own parser
# applies (frontmatter_end in actual-cli's src/rules/parse.rs, the source of truth:
# read it before changing this). A leading UTF-8 BOM is ignored; the first line is
# `---` once trailing whitespace is trimmed; a closing `---` follows; and no line
# between them is an unindented ATX heading, because a block with a heading in it
# is a markdown horizontal rule and the parser reads the file as v1. This plugin
# still never parses YAML: it only finds the fences. Reads with builtins and stops
# at the closing fence, so a v1 file (which starts with a `# ` title) costs one
# `read` and nothing is spawned. Mirrored by hasV2Header in register.js.
rules_file_has_v2_header() {
  local line first=1 heading=0 hashes rest
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    if [ "$first" = 1 ]; then
      first=0
      line=${line#$'\xef\xbb\xbf'}
      line=${line%"${line##*[![:space:]]}"}
      [ "$line" = '---' ] || return 1
      continue
    fi
    case "$line" in [[:space:]]*) continue ;; esac
    line=${line%"${line##*[![:space:]]}"}
    [ "$line" = '---' ] && { [ "$heading" = 0 ]; return; }
    hashes=${line%%[!#]*}
    rest=${line:${#hashes}}
    if [ "${#hashes}" -ge 1 ] && [ "${#hashes}" -le 6 ]; then
      case "$rest" in ' '*) heading=1 ;; esac
    fi
  done <"$1"
  return 1
}

# True when any rule file in the directory opens with an ADR header v2.
rules_have_v2_header() {
  local dir="$1" f
  [ -d "$dir" ] || return 1
  for f in "$dir"/*.md; do
    [ -e "$f" ] || continue
    # A file that cannot be opened is skipped, as the CLI skips it.
    rules_file_has_v2_header "$f" 2>/dev/null && return 0
  done
  return 1
}

# True when this repository has v2 rule files and the installed CLI cannot read
# them. The only state that changes behaviour: a v1 repository, or a CLI that
# has the marker, behaves exactly as before. Callers have already checked
# have_actual, because the probe spawns it. The cheap file check goes first so a
# v1 repository never spawns the probe.
adr_v2_unsupported() {
  rules_have_v2_header "$1" && ! have_adr_v2 "${2:-}"
}

# The first CLI release that speaks Codex's hook contract (`--codex-hook` on
# plan-check, impl-check, rules brief and session summary). Raise it with the
# README's Codex requirement.
CODEX_HOOK_MIN_CLI=0.15.0

# True when the installed CLI has `--codex-hook`. Like have_adr_v2 this reads the
# capability marker the help documents (`Capability marker: codex-hook`), not a
# version, and caches the answer per binary. Every Codex hook needs it: an older
# CLI rejects the flag, so preflight offers the upgrade and the gates stand down.
# $1 = refresh, as for have_adr_v2.
have_codex_hook() {
  have_cli_marker codex-hook codex-hook "${1:-}" plan-check --help
}

# --- The ADR refresh step (`actual adr refresh`) ---
#
# Every hook here but session-end.sh runs this before anything else, so each one
# reads rule files that are in step: signed out the CLI rewrites .actual/rules/
# from the accepted, normalized files in docs/adr/, and signed in from the
# repository's decisions in Actual AI, keeping the last good copy when the API is
# slow. A repository whose docs/adr/ holds decisions and no rule files is
# governed from its first hook call. `rules brief`, `plan-check` and
# `impl-check` never refresh by themselves, so a check run directly, as a review
# does, still judges the rule files committed at its head.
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
# capability markers above, so such a CLI costs one spawn and then none until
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
# does once a session and turn-start.sh once a prompt, as they re-probe the
# capability markers. Returns 0 when the refresh ran and its report is in
# ADR_REFRESH_REPORT, 1 otherwise; a failure of any kind leaves the hook to go on
# exactly as it would have. ADR_REFRESH_EXIT holds the CLI's exit status when it
# ran at all, for rules-brief.sh's ACTUAL_HOOK_DEBUG trace.
ADR_REFRESH_EXIT=""
adr_refresh_step() {
  local tier="$1" mode="${2:-}" ms limit errfile status file="" verdict="" rules
  ADR_REFRESH_STATE=off ADR_REFRESH_REPORT="" ADR_REFRESH_ROOT="" ADR_REFRESH_REPO_ROOT="" ADR_REFRESH_EXIT=""
  if [ "${ACTUAL_PLAN_GATE:-on}" = "off" ] || inside_actual_subprocess; then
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

  # The cached "no refresh", read the way have_cli_marker reads its entries:
  # only while it is newer than the binary.
  ADR_REFRESH_STATE=unsupported
  file=$(adr_v2_cache_file adr-refresh) || file=""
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
    # Only what the person can act on: a sign-in to redo, a repository that
    # isn't connected. A slow Actual AI or a renewal in the background mends
    # itself, and the rule files stay as they were meanwhile.
    while IFS= read -r item; do
      case "$item" in
        *'`actual login`'*|'No connected repository'*) problems="${problems}\\n- ${item}" ;;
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
      text="${text}\\n\\n$(json_escape "The adr-bootstrap skill it names drafts a first set of ADRs for this repository. Ask the user once, at the end of your next reply, whether they want it, and start it only if they say yes. After a no, don't offer it again this session.")"
      ;;
    normalize)
      text="${text}\\n\\n$(json_escape "The files it lists are ADRs in another format, which no check reads yet. Offer once, at the end of your next reply, to convert them with actual adr normalize: run it with --all --dry-run first and show the user what it would write, and write only on their yes. Don't offer the adr-bootstrap skill for them: it would draft them again beside the originals. Once they're converted, adr-bootstrap can draft what they don't cover. After a no, don't offer it again this session.")"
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

# --- Operator-facing messages ---

# Install matrix mirrors the one documented in skills/actual/SKILL.md.
#
# Phrased as an instruction to the agent, not just information for a human: the
# agent reads this text as SessionStart additionalContext, so ask it to actively
# offer the install rather than passively describe it. It must still ask the user
# first -- installing a global CLI is a machine-wide change the agent should never
# make unprompted. Do not use it from impl-gate.sh: Stop's systemMessage is shown to
# the user and never reaches Claude (see stop_install_notice).
#
# additionalContext is advisory, not a directive the agent is forced to
# act on -- unlike a deny, nothing about the hook protocol makes the agent interrupt
# what it is already doing to surface this. Observed on Claude Code 2.1.206, in two
# stages:
#   1. A softer "offer to install" phrasing, dropped into a session already mid-task
#      (a feature plan already underway), was silently absorbed into context and
#      never mentioned in any reply.
#   2. Adding "regardless of what else is in progress" / "in your very next reply"
#      fixed that -- the agent did mention it -- but then proceeded straight through
#      plan approval into implementation without ever getting an actual answer.
#      Mentioning something in passing and pausing for a decision are different
#      behaviors, and the text has to ask for the second one explicitly: naming the
#      question tool (AskUserQuestion, matching SKILL.md's existing convention) and
#      saying in so many words that a mention followed by continuing anyway does not
#      count as asking.
# This is still a probability improvement, not a guarantee: the fail-open contract
# (see plan-gate.sh) means a missing CLI can never become a real interrupt (a deny)
# just to make this more reliable, so the agent is always free to disregard it.
#
# Every SessionStart emits this, compaction and resume included, so it asks the
# agent not to repeat an offer the user already declined. plan-gate.sh's copy is a
# PreToolUse systemMessage, which reaches the user and not Claude.
install_message() {
  cat <<'EOF'
Actual plan-stage governance is configured for this repository (.actual/rules/ is
present), but the `actual` CLI is not on PATH, so plans are not being checked.

This is worth interrupting the current task for: mention it in your very next reply,
regardless of what else is in progress. Offer to install it now rather than just
describing the steps -- ask using an interactive question tool (e.g. AskUserQuestion)
so your turn actually pauses for the user's answer, and do not continue this task --
exploring, planning, or implementing -- until they respond. Mentioning this and then
carrying on anyway does not satisfy this; wait for the answer first. If the user
already declined it in this session, don't ask again.

If they agree, run one of these with the Bash tool:
  npm install -g @actualai/actual
  brew install actual-software/actual/actual

Then verify with: actual --version. If they decline, don't run anything --
installation stays optional -- but only resume the original task once they have
actually answered either way.
Docs: https://docs.actual.ai/install-cli
EOF
}

upgrade_message() {
  cat <<'EOF'
Actual plan-stage governance is configured for this repository (.actual/rules/ is
present), but the installed `actual` CLI has no `plan-check` subcommand, so plans
are not being checked.

This is worth interrupting the current task for: mention it in your very next reply,
regardless of what else is in progress. Offer to upgrade it now rather than just
describing the steps -- ask using an interactive question tool (e.g. AskUserQuestion)
so your turn actually pauses for the user's answer, and do not continue this task --
exploring, planning, or implementing -- until they respond. Mentioning this and then
carrying on anyway does not satisfy this; wait for the answer first.

If they agree, run one of these with the Bash tool:
  npm install -g @actualai/actual@latest
  brew upgrade actual-software/actual/actual

Then verify with: actual plan-check --help. If they decline, don't run anything --
upgrading stays optional -- but only resume the original task once they have
actually answered either way.
EOF
}

# For a repository with committed rules whose `actual` is on PATH but fails
# `actual --version`. Nothing there is checked, and the gates only report that
# they did not run, so this asks the way install_message does. A CLI that
# cannot run cannot name the channel that installed it, so both commands go
# out, and Homebrew's is `reinstall` because `brew install` leaves an installed
# formula as it is.
reinstall_interrupt() {
  cat <<'EOF'
Actual governance is configured for this repository (.actual/rules/ is present),
but the installed `actual` CLI does not run: `actual --version` failed, so no plan
or diff is being checked.

This is worth interrupting the current task for: mention it in your very next reply,
regardless of what else is in progress. Offer to reinstall it now rather than just
describing the steps -- ask using an interactive question tool (e.g. AskUserQuestion)
so your turn actually pauses for the user's answer, and do not continue this task --
exploring, planning, or implementing -- until they respond. Mentioning this and then
carrying on anyway does not satisfy this; wait for the answer first. If the user
already declined it in this session, don't ask again.

If they agree, run whichever of these installed it, with the Bash tool:
  npm install -g @actualai/actual
  brew reinstall actual-software/actual/actual

Check which first: `ls -l "$(command -v actual)"` shows a link into Homebrew's
Cellar for a Homebrew install and into node_modules for an npm one. Running the
other command would add a second copy instead of repairing this one, so ask the
user if neither applies.

Then verify with: actual --version. If they decline, don't run anything --
reinstalling stays optional -- but only resume the original task once they have
actually answered either way.
EOF
}

# Upgrade advice for a CLI older than MIN_CLI_VERSION, which preflight.sh gives
# in a repository with committed rules, in one of three forms. $1 is the
# installed version.
#
# This one is for a CLI older than GATES_MIN_CLI_VERSION when a session starts.
# Some check there is not running in full, so the user believes their work is
# governed when part of it is not: the false sense of safety that earns
# install_message its interrupt-and-wait wording.
min_version_interrupt() {
  local installed="$1" how
  how=$(upgrade_instructions)
  cat <<EOF
Actual governance is configured for this repository (.actual/rules/ is present),
but the installed \`actual\` CLI is ${installed} and its checks need ${GATES_MIN_CLI_VERSION} or
later to run in full, so some of your changes can go unchecked. This plugin
needs ${MIN_CLI_VERSION} or later.

This is worth interrupting the current task for: mention it in your very next reply,
regardless of what else is in progress. Offer to upgrade it now rather than just
describing the steps -- ask using an interactive question tool (e.g. AskUserQuestion)
so your turn actually pauses for the user's answer, and do not continue this task --
exploring, planning, or implementing -- until they respond. Mentioning this and then
carrying on anyway does not satisfy this; wait for the answer first.

${how}

Then verify with: actual --version. If they decline, don't run anything --
upgrading stays optional -- but only resume the original task once they have
actually answered either way.
EOF
}

# The same news for every later SessionStart: resume, clear, compact and fork.
# The interrupt asked when the session started, and asking that way again after
# each compaction would put a user who said no in front of the same blocking
# question until they upgrade. So this asks at a pause, and not after a no.
min_version_reminder() {
  local installed="$1" how
  how=$(upgrade_instructions)
  cat <<EOF
Actual governance is configured for this repository (.actual/rules/ is present),
but the installed \`actual\` CLI is ${installed} and its checks need ${GATES_MIN_CLI_VERSION} or
later to run in full, so some of your changes can go unchecked. This plugin
needs ${MIN_CLI_VERSION} or later.

This session is already under way, so this does not need to interrupt the task
in progress. At a natural pause, such as the end of your next reply, mention it
once and offer to upgrade, asking with an interactive question tool (e.g.
AskUserQuestion). If the user already declined it in this session, don't ask again.

${how}

Then verify with: actual --version. If they decline, don't run anything --
upgrading stays optional.
EOF
}

# The ADR header v2 counterpart of the upgrade messages above. Same escalation
# as them, for the same reason: the gates are supposed to block, and against v2
# files an old CLI would judge from the wrong scope, so the user believes they
# are governed when they are not. The gates stand down on this path (see
# adr_v2_unsupported), so nothing is checked until the CLI is upgraded.
adr_v2_upgrade_message() {
  local msg
  msg=$(cat <<'EOF'
Actual governance is configured for this repository, and its .actual/rules/ files
use the ADR header v2 format (a YAML header at the top of each file), but the
installed `actual` CLI is too old to read it (it needs @MIN_CLI@ or newer). Plans and
changes are not being checked against these rules, and rule briefing is off, until
the CLI is upgraded.

This is worth interrupting the current task for: mention it in your very next reply,
regardless of what else is in progress. Offer to upgrade it now rather than just
describing the steps -- ask using an interactive question tool (e.g. AskUserQuestion)
so your turn actually pauses for the user's answer, and do not continue this task --
exploring, planning, or implementing -- until they respond. Mentioning this and then
carrying on anyway does not satisfy this; wait for the answer first.

If they agree, run one of these with the Bash tool:
  npm install -g @actualai/actual@latest
  brew upgrade actual-software/actual/actual

Then verify with: actual rules brief --help (it should name adr-header-v2). If they
decline, don't run anything -- upgrading stays optional -- but only resume the
original task once they have actually answered either way.
EOF
)
  printf '%s\n' "${msg//@MIN_CLI@/$ADR_V2_MIN_CLI}"
}

# One line, for the places the full message above does not fit: a PreToolUse
# notice and Stop's user-facing systemMessage, both repeated on every plan and
# every turn. What failed and the command that fixes it.
adr_v2_standdown_notice() {
  printf '%s' "Actual governance stood down: .actual/rules/ uses the ADR header v2 format, which the installed \`actual\` CLI is too old to read (needs ${ADR_V2_MIN_CLI}+), so $1. Upgrade with \`npm install -g @actualai/actual@latest\` or \`brew upgrade actual-software/actual/actual\`."
}

# For a CLI from GATES_MIN_CLI_VERSION up to MIN_CLI_VERSION. Every check runs
# on it, so nothing it lacks leaves work unchecked, and the agent offers the
# upgrade at a pause rather than stopping the task. preflight.sh appends this
# to the message that governance is active.
min_version_offer() {
  local installed="$1" how
  how=$(upgrade_instructions)
  cat <<EOF
The installed \`actual\` CLI is ${installed}, and the actual plugin loaded in this
session needs ${MIN_CLI_VERSION} or later, so some of what it adds may not work as
documented.

Every check above runs on this version, so this does not need to interrupt the
task in progress. At a natural pause, such as the end of your next reply, mention
it once and offer to upgrade, asking with an interactive question tool (e.g.
AskUserQuestion). If the user already declined it in this session, don't ask again.

${how}

Then verify with: actual --version. If they decline, don't run anything --
upgrading stays optional.
EOF
}

# For a repository whose docs/adr/ holds decision files while .actual/rules/
# holds none, where a session start used to say nothing: no check reads those
# decisions, and the refresh is what writes their rule files. $1 is how many
# files (docs_adr_decision_files), $2 the refresh step's state and $3 the
# installed version, which the upgrade offer names. Offered at a pause, as
# min_version_offer is: the session loses nothing it had before.
docs_adr_without_rules_notice() {
  local n="$1" state="$2" installed="${3:-}" how lead
  lead="This repository keeps ${n} decision file(s) under docs/adr/, but .actual/rules/
holds no rule files, so no plan or diff is checked against those decisions."
  case "$state" in
    no-cli)
      cat <<EOF
${lead} The
\`actual\` CLI writes a rule file for each accepted, normalized ADR there, and it
is not on PATH.

This does not need to interrupt the task in progress. At a natural pause, such as
the end of your next reply, mention it once and offer to install it,
asking with an interactive question tool (e.g.
AskUserQuestion). If the user already declined it in this session, don't ask again.

If they agree, run one of these with the Bash tool:
  npm install -g @actualai/actual
  brew install actual-software/actual/actual

Then verify with: actual adr --help (it should name refresh). If they decline,
don't run anything -- installation stays optional.
EOF
      ;;
    unsupported)
      how=$(upgrade_instructions)
      cat <<EOF
${lead} This
plugin's hooks write them with \`actual adr refresh\`, which the installed
\`actual\` CLI${installed:+ (${installed})} doesn't have yet.

This does not need to interrupt the task in progress. At a natural pause, such as
the end of your next reply, mention it once and offer to upgrade,
asking with an interactive question tool (e.g.
AskUserQuestion). If the user already declined it in this session, don't ask again.

${how}

Then verify with: actual adr --help (it should name refresh). If they decline,
don't run anything -- upgrading stays optional.
EOF
      ;;
    *)
      cat <<EOF
${lead}
Signed out, a file gets a rule file once it is accepted and \`actual adr check\`
passes it, and that check names what each file still needs; signed in, rule
files come from this repository's decisions in Actual AI instead. Mention this
to the user once, at a natural pause, and change none of those files without
their yes.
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

# Codex's counterparts of min_version_interrupt and min_version_reminder, for a
# CLI without `--codex-hook` (have_codex_hook). Under Codex nothing runs on such
# a CLI -- not the gates and not briefing -- so it always takes the interrupt
# when a session starts and the reminder after that. $1 is the installed
# version, empty when cli_version could not read one.
codex_min_version_interrupt() {
  local how
  how=$(upgrade_instructions)
  cat <<EOF
$(codex_min_version_lead "$1")

This is worth interrupting the current task for: mention it in your very next reply,
regardless of what else is in progress. Offer to upgrade it now rather than just
describing the steps -- ask using an interactive question tool (e.g. AskUserQuestion)
so your turn actually pauses for the user's answer, and do not continue this task --
exploring, planning, or implementing -- until they respond. Mentioning this and then
carrying on anyway does not satisfy this; wait for the answer first.

${how}

Then verify with: actual plan-check --help (it should name codex-hook). If they
decline, don't run anything -- upgrading stays optional -- but only resume the
original task once they have actually answered either way.
EOF
}

codex_min_version_reminder() {
  local how
  how=$(upgrade_instructions)
  cat <<EOF
$(codex_min_version_lead "$1")

This session is already under way, so this does not need to interrupt the task
in progress. At a natural pause, such as the end of your next reply, mention it
once and offer to upgrade, asking with an interactive question tool (e.g.
AskUserQuestion). If the user already declined it in this session, don't ask again.

${how}

Then verify with: actual plan-check --help (it should name codex-hook). If they
decline, don't run anything -- upgrading stays optional.
EOF
}

codex_min_version_lead() {
  local installed="${1:-an older release}"
  cat <<EOF
Actual governance is configured for this repository (.actual/rules/ is present),
but the installed \`actual\` CLI (${installed}) predates its Codex support, which
needs ${CODEX_HOOK_MIN_CLI} or later. Until it is upgraded, no plan or change is
checked against these rules and rule briefing is off.
EOF
}

# One line for the Stop hook, in the manner of adr_v2_standdown_notice.
codex_standdown_notice() {
  printf '%s' "Actual governance stood down: the installed \`actual\` CLI predates its Codex support (needs ${CODEX_HOOK_MIN_CLI}+), so this turn was not checked against .actual/rules/. Upgrade with \`npm install -g @actualai/actual@latest\` or \`brew upgrade actual-software/actual/actual\`."
}

# The agent-facing messages in this file are written for Claude Code, and three
# of their phrases name what only Claude Code has: an interactive question tool
# (AskUserQuestion) and a tool named Bash. Codex's default mode has no question
# tool -- a question is asked by ending the turn on it -- and calls its shell
# something else. This rewrites those phrases, and only those, for Codex, so the
# messages keep one source. A message whose wording drifts from these patterns
# would keep its Claude Code text; the harness checks no Codex output names
# either tool.
codex_phrasing() {
  local s="$1"
  s=${s//"ask using an interactive question tool (e.g. AskUserQuestion)
so your turn actually pauses for the user's answer"/"ask the user in your reply and end your
turn on that question, so it actually pauses for the user's answer"}
  s=${s//"asking with an interactive question tool (e.g.
AskUserQuestion)."/"asking the user in your
reply."}
  s=${s//", with the Bash tool:"/":"}
  s=${s//" with the Bash tool:"/":"}
  printf '%s' "$s"
}

# How to upgrade, for the messages above. `actual version --json` names the
# command for the channel that installed this CLI, which it reads from its own
# path. Without --check it answers from local facts, so a session start never
# waits on the registry. A CLI older than that subcommand gets both commands,
# and a way to tell which applies: running the other would leave a second
# `actual` on PATH.
#
# The agent runs this command on the user's yes, so it is passed on only when
# it is one actual-cli names for its two channels, compared whole: a prefix
# match would also pass `npm install -g @actualai/actual @someone/else`. A CLI
# installed some other way always gets the release page below, which is also
# the release_url actual-cli reports.
upgrade_instructions() {
  local out="" channel="" cmd=""
  out=$(run_actual version --json) || out=""
  if [ -n "$out" ] && ! has_unicode_escape "$out"; then
    channel=$(extract_json_string_field "$out" channel) || channel=""
    cmd=$(extract_json_string_field "$out" upgrade_command) || cmd=""
  fi
  case "$cmd" in
    'brew upgrade actual-software/actual/actual') ;;
    'npm install -g @actualai/actual'|'npm install -g @actualai/actual@latest') ;;
    *) cmd="" ;;
  esac

  if [ -n "$cmd" ]; then
    cat <<EOF
If they agree, run this with the Bash tool:
  ${cmd}
EOF
  elif [ "$channel" = "other" ]; then
    cat <<'EOF'
It was installed without Homebrew or npm, so don't run either of those: each would
add a second copy instead of upgrading this one. If they agree, help them replace
it with the latest release from https://github.com/actual-software/actual-releases/releases/latest.
EOF
  else
    cat <<'EOF'
If they agree, run whichever of these installed it, with the Bash tool:
  npm install -g @actualai/actual@latest
  brew upgrade actual-software/actual/actual

Check which first: `ls -l "$(command -v actual)"` shows a link into Homebrew's
Cellar for a Homebrew install and into node_modules for an npm one. Running the
other command would add a second copy instead of upgrading this one, so ask the
user if neither applies.
EOF
  fi
}

# User-facing counterparts of install_message and the upgrade advice above, for
# impl-gate.sh only. Stop's systemMessage is shown to the user and does not
# reach Claude, and it is emitted again at the end of every turn until the CLI
# can actually run the check. The agent-directed essay (AskUserQuestion, "your
# very next reply") is the wrong text for that channel and that cadence.
# SessionStart already delivers the essay as additionalContext, which is the
# channel the agent reads. These stay one sentence: what failed, and the
# command that fixes it.
stop_install_notice() {
  cat <<'EOF'
Actual implementation governance did not run: the `actual` CLI is not installed, so this turn's diff was not checked against .actual/rules/. Install it with `npm install -g @actualai/actual` or `brew install actual-software/actual/actual`.
EOF
}

stop_impl_upgrade_notice() {
  cat <<'EOF'
Actual implementation governance did not run: the installed `actual` CLI has no `impl-check` subcommand, so this turn's diff was not checked against .actual/rules/. Upgrade it with `npm install -g @actualai/actual@latest` or `brew upgrade actual-software/actual/actual`.
EOF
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

# Valid on both hosts as it is. Under Codex the text is rewritten first, since it
# is the channel the install and upgrade offers reach the agent through. $2, when
# given, is more context that is already JSON-string-escaped (adr_refresh_news)
# and follows the text; either one may be empty.
emit_sessionstart_context() {
  local text="$1" more="${2:-}"
  is_codex_host && text=$(codex_phrasing "$text")
  text=$(json_escape "$text")
  if [ -n "$text" ] && [ -n "$more" ]; then
    text="${text}\\n\\n${more}"
  else
    text="${text}${more}"
  fi
  printf '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$text"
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
# `/override` from the release after 0.18.0, a rewrite that stays, and the
# plugin's old name `/actual-cli:override` up to 0.18.0; that branch goes in the
# change that raises GATES_MIN_CLI_VERSION to the later release.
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
  local head rest sentence name from to out
  head=${s%"$start"*}
  rest=${s#"$head"}
  if [ "$head" = "$s" ] || [ "${rest#*"$end"}" = "$rest" ]; then
    printf '%s' "$s"
    return 0
  fi
  sentence="${rest%%"$end"*}${end}"
  rest=${rest#*"$end"}
  for name in '/override' '/actual-cli:override'; do
    from="\`${name} "
    to="\`${OVERRIDE_COMMAND} "
    out=""
    while [ "${sentence#*"$from"}" != "$sentence" ]; do
      out="${out}${sentence%%"$from"*}${to}"
      sentence=${sentence#*"$from"}
    done
    sentence="${out}${sentence}"
  done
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

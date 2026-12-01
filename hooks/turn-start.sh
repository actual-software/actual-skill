#!/usr/bin/env bash
# turn-start.sh - UserPromptSubmit hook: mark the commit each turn starts from.
#
# impl-gate.sh checks the turn's diff at Stop. Diffed against HEAD, work the
# agent committed during the turn, or committed and pushed, is already in
# HEAD by then, so the tree is clean and the check reports nothing to check.
# This hook runs as each turn starts and hands the UserPromptSubmit envelope to
# `actual impl-check --claude-hook`. The CLI dispatches on the envelope's
# hook_event_name: on UserPromptSubmit it records HEAD for the session and
# prints nothing, and the Stop check then diffs against the commit the turn
# started from instead.
#
# In Claude Code the CLI's output is discarded, because a UserPromptSubmit
# hook's stdout is added to the prompt; Codex is below. What this hook may add
# there is the news of the CLI's ADR refresh step, which runs before anything
# else here, as in every hook (lib/bootstrap.sh): the turn's tool-call hooks
# keep theirs on disk, and the next prompt hands it all over. Any failure only
# leaves the Stop check diffing against HEAD as it did before this hook existed.
#
# The one exception, on both hosts: in a repository with rules, a CLI that is
# missing, cannot run, or is too old for this plugin (cli_block_message), or
# one that refuses this plugin's version (exit VERSION_BLOCK_EXIT), blocks the
# prompt with a message that says what to install or run. Governance that
# cannot run must not look like governance that passed.
#
# Codex (ACTUAL_HOOK_HOST=codex) sends the same event, and there the CLI may
# answer. Codex has no mod to ask the user when a check blocks, so the gates
# end the turn instead (--codex-ask) and the CLI keeps the conflicts. On the
# next prompt it replies with one of two shapes, which this hook forwards
# (forward_codex_reply "stop context") and nothing else:
#   - the conflicts, as additionalContext the agent reads with the message;
#   - for a typed `actual override <rule-id|all> [code] [reason]`, the
#     override recorded and {"continue":false,"stopReason":...}, which keeps
#     the prompt from the agent and tells the user what was overridden.
# Claude Code's output is still discarded.

set -uo pipefail

SCRIPT_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib/bootstrap.sh
. "${SCRIPT_DIR}/lib/bootstrap.sh"

# Drain stdin before any early exit, so the caller never sees SIGPIPE.
payload=$(cat)

# The same switches as the gates: off for all hooks, and never inside one of
# actual-cli's own subprocesses.
if [ "${ACTUAL_PLAN_GATE:-on}" = "off" ] || inside_actual_subprocess; then
  exit 0
fi

# The CLI's ADR refresh runs first, asking a CLI again once a prompt that the
# cache says has no refresh. This is where the agent hears the refresh's news,
# with any the turn's other hooks kept: every exit below goes through finish,
# but for a block or a Codex reply of the CLI's own, whose shape takes nothing
# beside it, so the news waits on disk for the next prompt.
adr_refresh_step turn recheck

finish() {
  local news
  news=$(adr_refresh_news)
  [ -n "$news" ] && emit_prompt_context_raw "$news"
  exit 0
}

dir=$(rules_dir)
if ! rules_present "$dir"; then
  finish
fi

# refresh re-reads the version once a turn: an upgrade that keeps an older
# mtime (Homebrew's does) is invisible to the cache's -nt test.
if block=$(cli_block_message "$dir" refresh); then
  adr_refresh_keep_news
  emit_version_block UserPromptSubmit "$block"
  exit 0
fi

# Resolve --rules-dir and the root exactly as impl-gate.sh does. The CLI keys
# the record on (session_id, rules dir), so the Stop check only finds it under
# the same directory.
repo_root=$(resolve_repo_root)
cd "$repo_root" 2>/dev/null || true

# printf is silenced too: a CLI that exits before reading the payload breaks the
# pipe, and bash reports the failed write on stderr when SIGPIPE is ignored.
#
# ACTUAL_TURN_START_LOG=<file> opts in to a trace: the CLI's output, stderr and
# exit status are appended to that file, so a record that never gets written
# can be diagnosed. Nothing reaches stderr either way.
stderr_file=$(mktemp "${TMPDIR:-/tmp}/actual-turn-start.XXXXXX") || exit 0
trap 'rm -f "$stderr_file"' EXIT
reply=$(printf '%s' "$payload" 2>/dev/null | actual impl-check "$(hook_flag)" --rules-dir "$dir" 2>"$stderr_file")
status=$?
if [ -n "${ACTUAL_TURN_START_LOG:-}" ]; then
  { printf '%s\n' "$reply"; cat "$stderr_file"
    printf 'turn-start: exit=%s rules-dir=%s\n' "$status" "$dir"; } 2>/dev/null >>"$ACTUAL_TURN_START_LOG"
fi
if [ "$status" -eq "$VERSION_BLOCK_EXIT" ]; then
  adr_refresh_keep_news
  emit_version_block UserPromptSubmit "$(version_refusal "$stderr_file")"
  exit 0
fi
if [ "$status" -eq 0 ] && is_codex_host && forward_codex_reply "$reply" "stop context"; then
  adr_refresh_keep_news
  exit 0
fi
finish

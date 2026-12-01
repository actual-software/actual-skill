#!/usr/bin/env bash
# preflight.sh - SessionStart hook: CLI bootstrap preflight.
#
# When a session starts, in any repository, the CLI first brings itself and
# this plugin up to date (`actual update --auto --agent <host> --budget 20`),
# so the session runs on the latest of both. The CLI does nothing when it is
# current, offline, under CI, root, or inside one of its own subprocesses, and
# returns within its budget either way; the watchdog below stops one that
# does not (UPDATE_CALL_TIMEOUT), inside the hook's 30-second timeout. A CLI without the subcommand
# exits at once. Under Codex the plugin's hooks are user-level entries the CLI
# writes from hooks/codex-user-hooks.json, pointed at its own copy of the
# plugin, so an update never asks the user to trust them again.
#
# The CLI's ADR refresh runs next, as in every hook but session-end.sh
# (lib/bootstrap.sh, adr_refresh_step), and this hook hands the agent its news,
# any news the other hooks kept, and the problems a person can act on. Past
# that it is silent in a repository without rules, apart from one offer at a
# pause where docs/adr/ holds decisions that no rule file carries yet
# (docs_adr_without_rules_notice).
#
# With rules, two things, neither of which waits on the network:
#   - A CLI that is missing, cannot run, or is older than this plugin needs
#     (cli_block_message) is shown to the user, who cannot work here until it
#     is fixed: turn-start.sh blocks the first prompt with the same message.
#   - Otherwise, the agent is told governance is active.
#
# Registered for startup, resume, clear, compact, and fork so the message is
# restored after compaction. Each one re-reads the installed version (refresh),
# so an upgrade is seen at the next session event.
#
# Codex (ACTUAL_HOOK_HOST=codex): after a compact or clear it also resets the
# CLI's record of what this session was briefed (`rules brief
# --codex-session-start`), which Claude Code's mod does there: the model has
# lost that text, so the next read should brief again.

set -uo pipefail

SCRIPT_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib/bootstrap.sh
. "${SCRIPT_DIR}/lib/bootstrap.sh"

# Read the envelope before any early exit, so the caller never sees SIGPIPE.
envelope=$(cat)

# A subprocess actual-cli spawned is not a session to brief (see
# inside_actual_subprocess).
if hooks_off; then
  exit 0
fi

# Before the refresh and the version check below, so both see the updated CLI.
if have_actual && is_session_startup "$envelope"; then
  host=claude
  is_codex_host && host=codex
  run_actual_within "$UPDATE_CALL_TIMEOUT" /dev/null update --auto --agent "$host" --budget 20 >/dev/null
fi

# The refresh runs before the count, so the count below takes in any rule file it just
# wrote. `recheck` asks a CLI again that the cache says has no refresh, once a
# session, as the version is read afresh below.
adr_refresh_step turn recheck

dir=$(rules_dir)
count=$(rules_count "$dir")
shown=""

if [ "$count" -eq 0 ]; then
  news=$(adr_refresh_news problems)
  notice=""
  if [ -n "$ADR_REFRESH_ROOT" ]; then
    files=$(docs_adr_decision_files "$ADR_REFRESH_ROOT")
    if [ "$files" -gt 0 ]; then
      installed=""
      [ "$ADR_REFRESH_STATE" = unsupported ] && installed=$(cli_version)
      notice=$(docs_adr_without_rules_notice "$files" "$ADR_REFRESH_STATE" "$installed")
    fi
  fi
  if [ -n "$notice" ] || [ -n "$news" ]; then
    emit_sessionstart_context "$notice" "$news"
  fi
  exit 0
fi

# The block is shown to the user, and the refresh's news waits on disk for the
# next hook that can hand it to the agent.
if block=$(cli_block_message "$dir" refresh); then
  adr_refresh_keep_news
  emit_version_block SessionStart "$block"
  exit 0
fi

# No sentence about rule briefing. One used to promise that rules are surfaced
# on a read, which a compaction makes untrue: brief memory and the mod's budget
# survive it, so every decision briefed before the compaction stays quiet
# afterwards while the model has lost the text. Say it again when
# `--claude-session-start` resets that memory.
if is_codex_host; then
  # Only compact and clear reset anything; the CLI ignores every other source.
  # Silent, and bounded by this hook's own timeout like every call above.
  repo_root=$(resolve_repo_root)
  printf '%s' "$envelope" 2>/dev/null \
    | actual rules brief --codex-session-start --repo "$repo_root" --rules-dir "$dir" >/dev/null 2>&1
  plan_clause="the plan a Plan-mode turn proposes, when that turn ends"
  # Codex shows nothing else that says the checks are on, so the user is told
  # once as a session starts or resumes, not after every compact or clear, and
  # not when both checks are switched off.
  case "${envelope//[[:space:]]/}" in
    *'"source":"startup"'* | *'"source":"resume"'*)
      if ! { plan_check_off && impl_check_off; }; then
        adrs="ADRs"
        [ "$count" -eq 1 ] && adrs="ADR"
        shown="Actual AI checks this repository's changes against its ${count} ${adrs}."
      fi
      ;;
  esac
else
  plan_clause="your implementation plan when you exit plan mode"
fi
# Only the checks that are switched on. With both off, say so: the rules still
# govern the files this session reads and writes, through briefing.
diff_clause="your accumulated diff at the end of each turn"
if plan_check_off && impl_check_off; then
  msg="Actual governance is configured for this repository (${count} rule file(s) in ${dir}), but its plan and implementation checks are switched off. Set ACTUAL_HOOKS=off to disable every Actual hook."
else
  lead="Actual governance is active"
  if plan_check_off; then
    checked="$diff_clause"
  elif impl_check_off; then
    checked="$plan_clause"
  else
    lead="Actual plan- and implementation-stage governance is active"
    checked="${plan_clause}, and against ${diff_clause}"
  fi
  msg="${lead}: ${count} rule file(s) in ${dir} will be checked against ${checked}. Set ACTUAL_HOOKS=off to disable."
fi
emit_sessionstart_context "$msg" "$(adr_refresh_news problems)" "${shown:-}"

#!/usr/bin/env bash
# preflight.sh - SessionStart hook: CLI bootstrap preflight.
#
# The CLI's ADR refresh runs first, as in every hook but session-end.sh
# (lib/bootstrap.sh, adr_refresh_step), and this hook hands the agent its news,
# any news the other hooks kept, and the problems a person can act on. Past
# that it is silent in a repository without rules, apart from one offer at a
# pause where docs/adr/ holds decisions that no rule file carries yet
# (docs_adr_without_rules_notice).
#
# With rules, three things, none of which waits on the network:
#   - When a Claude Code session starts, `actual plugin update --background`
#     is launched and left running: the CLI keeps this plugin up to date, at
#     most once a day, and never prints anything. A CLI without the subcommand
#     exits at once, as unseen. Never under Codex: an update there turns the
#     hooks off until the user trusts them again in /hooks, and replaces the
#     plugin directory the running session's own hooks are read from.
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

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/bootstrap.sh
. "${SCRIPT_DIR}/lib/bootstrap.sh"

# Read the envelope before any early exit, so the caller never sees SIGPIPE.
envelope=$(cat)

# A subprocess actual-cli spawned is not a session to brief (see
# inside_actual_subprocess).
if [ "${ACTUAL_PLAN_GATE:-on}" = "off" ] || inside_actual_subprocess; then
  exit 0
fi

# The refresh runs first, so the count below takes in any rule file it just
# wrote. `recheck` asks a CLI again that the cache says has no refresh, once a
# session, as the version is read afresh below.
adr_refresh_step turn recheck

dir=$(rules_dir)
count=$(rules_count "$dir")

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

if have_actual && is_session_startup "$envelope" && ! is_codex_host; then
  actual plugin update --background --agent claude </dev/null >/dev/null 2>&1 &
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
  msg="Actual plan- and implementation-stage governance is active: ${count} rule file(s) in ${dir} will be checked against the plan a Plan-mode turn proposes, when that turn ends, and against your accumulated diff at the end of each turn. Set ACTUAL_PLAN_GATE=off to disable."
else
  msg="Actual plan- and implementation-stage governance is active: ${count} rule file(s) in ${dir} will be checked against your implementation plan when you exit plan mode, and against your accumulated diff at the end of each turn. Set ACTUAL_PLAN_GATE=off to disable."
fi
emit_sessionstart_context "$msg" "$(adr_refresh_news problems)"

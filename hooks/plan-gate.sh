#!/usr/bin/env bash
# plan-gate.sh - PreToolUse hook on ExitPlanMode: the plan/implementation boundary.
#
# Fires when the agent calls ExitPlanMode -- after the plan has been written, and
# before the user's plan-approval dialog. A denied plan therefore never reaches the
# human as an approvable artifact; the agent revises first. That ordering is observed
# behavior, not a documented contract: verified on Claude Code 2.1.231, where a hook
# deny logs "ExitPlanMode tool permission denied" and no approval dialog is shown.
#
# This wrapper does only cheap shell checks and then hands the raw hook envelope to
# `actual plan-check --claude-hook`, which resolves the plan text and returns the
# verdict. It never parses JSON (see hooks/lib/bootstrap.sh for why). Plan
# resolution lives in the CLI: prefer tool_input.plan / tool_input.planFilePath
# (current Claude Code injects both), then the transcript plan_mode attachment.
#
# Fail-open contract: every unexpected condition exits 0 and leaves the normal
# permission flow untouched. Only an explicit deny (JSON or exit 2) can block.
# A conforming plan must not emit permissionDecision:allow -- a gate does not grant
# approval on the user's behalf. Pass = empty stdout, or JSON with no decision.
#
# Codex (ACTUAL_HOOK_HOST=codex) has no ExitPlanMode. Plan mode there ends with a
# turn whose final message proposes the plan, so this runs on every Stop instead,
# beside impl-gate.sh, and `actual plan-check --codex-hook` reads the turn's mode
# and plan from the rollout: a turn that was not in Plan mode prints nothing. A
# conflicting plan gets Stop's {"decision":"block","reason"}, which sends the
# agent back to revise it; the user has already seen the first draft by then.
# impl-gate.sh runs on the same Stop and already reports a missing, unreadable or
# too-old CLI, so under Codex this script says nothing about those.

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/bootstrap.sh
. "${SCRIPT_DIR}/lib/bootstrap.sh"

# 1. Drain stdin before any early exit, so the caller never sees SIGPIPE.
payload=$(cat)

# 2. Explicit opt-out, and a no-op inside actual-cli's own subprocesses (see
#    inside_actual_subprocess).
if [ "${ACTUAL_PLAN_GATE:-on}" = "off" ] || inside_actual_subprocess; then
  exit 0
fi

# The CLI's ADR refresh, so the plan is judged against rule files in step
# (lib/bootstrap.sh). Its news waits for the next prompt: a PreToolUse answer's
# context does not reach the model once the call goes on to the plan's approval,
# and Codex's Stop reply takes nothing beside a verdict.
adr_refresh_first turn

# The Codex path: same checks, Stop-shaped output, and silent wherever
# impl-gate.sh speaks for both gates.
if is_codex_host; then
  dir=$(rules_dir)
  rules_present "$dir" && have_actual || exit 0
  adr_v2_unsupported "$dir" && exit 0
  have_codex_hook || exit 0

  stderr_file=$(mktemp "${TMPDIR:-/tmp}/actual-plan-gate.XXXXXX") || exit 0
  trap 'rm -f "$stderr_file"' EXIT
  repo_root=$(resolve_repo_root)
  cd "$repo_root" 2>/dev/null || true

  ask=$(codex_ask_flag)
  rank=$(rank_flag)
  # Split on purpose: codex_ask_flag and rank_flag print fixed flags.
  # shellcheck disable=SC2086
  verdict=$(printf '%s' "$payload" | actual plan-check --codex-hook $ask $rank --rules-dir "$dir" 2>"$stderr_file")
  status=$?
  case "$status" in
    0) forward_codex_reply "$verdict" "block notice stop" ;;
    2)
      # A usage error is not a deny (see is_cli_usage_error); anything else on
      # exit 2 is the CLI's fallback block, whose stderr Codex hands the agent.
      if is_cli_usage_error "$stderr_file"; then
        IFS= read -r err_line <"$stderr_file" || true
        emit_stop_notice \
          "Actual plan governance did not run (actual plan-check rejected its invocation: ${err_line}); this plan was not checked against .actual/rules/."
        exit 0
      fi
      cat "$stderr_file" >&2
      exit 2
      ;;
    *)
      emit_stop_notice \
        "Actual plan governance did not run (actual plan-check exited ${status}); this plan was not checked against .actual/rules/."
      ;;
  esac
  exit 0
fi

# 3. No committed rules means nothing to govern. Silent no-op -- no output at all --
#    so installing the plugin is invisible in unrelated repositories.
#    The rules directory is resolved once, here, and reused by 4b and 5: it
#    spawns `git rev-parse`, and it must be resolved BEFORE the cd below, because
#    root resolution reads cwd (see resolve_repo_root).
dir=$(rules_dir)
if ! rules_present "$dir"; then
  exit 0
fi

# 4. Rules exist but the CLI is missing: say so, decide nothing.
if ! have_actual; then
  emit_pretooluse_notice "$(install_message)"
  exit 0
fi

# 4b. Rules written in the ADR header v2 format that this CLI cannot read: it
#     would score the plan against the wrong scope without saying so. Stand down
#     with a one-line notice -- fail open, as for every other condition here.
if adr_v2_unsupported "$dir"; then
  emit_pretooluse_notice "$(adr_v2_standdown_notice 'this plan was not checked against them')"
  exit 0
fi

# 5. Delegate. Do not probe `plan-check --help` here: SessionStart already
#    checked the CLI's version, and a probe is wasted work on the plan boundary.
#    (4b above reads the cached ADR v2 answer, not a fresh probe.) An old CLI's
#    unknown-subcommand exit 2 is classified below as upgrade + fail-open, not deny.
#    Pass --rules-dir so the CLI scores the same directory this hook just checked,
#    including ACTUAL_RULES_DIR: `dir` is the one rules_present and 4b answered
#    for, resolved before the cd so a move cannot change the question.
stderr_file=$(mktemp "${TMPDIR:-/tmp}/actual-plan-gate.XXXXXX") || exit 0
trap 'rm -f "$stderr_file"' EXIT

# cd to the repo root for any other cwd-relative CLI discovery.
repo_root=$(resolve_repo_root)
cd "$repo_root" 2>/dev/null || true

# ACTUAL_GATE_RANK=off skips the stage-2 rank before the judge (see rank_flag).
rank=$(rank_flag)
# Split on purpose: rank_flag prints a fixed flag or nothing.
# shellcheck disable=SC2086
verdict=$(printf '%s' "$payload" | actual plan-check --claude-hook $rank --rules-dir "$dir" 2>"$stderr_file")
status=$?
take_telemetry_debug_line "$stderr_file"

# decide prints what this hook emits. Its output is captured so telemetry debug
# mode can add its line to the systemMessage (see bootstrap.sh).
decide() {
case "$status" in
  0)
    # Forward a verdict only when it is one of two recognized, allowlisted shapes.
    # permissionDecision:allow is never valid here -- a conforming plan must leave
    # the approval dialog intact -- and the CLI contract is deny-or-notice-or-silent,
    # so this is defense in depth. Allowlisting the shapes this gate may act on,
    # rather than blocklisting the ones it must not, keeps every unrecognized shape
    # (an escaped "allow", garbage, a future field) on the fail-safe side: no
    # decision, not a forwarded verdict.
    trimmed=${verdict#"${verdict%%[![:space:]]*}"}
    trimmed=${trimmed%"${trimmed##*[![:space:]]}"}
    if [ "${trimmed#\{}" != "$trimmed" ] && [ "${trimmed%\}}" != "$trimmed" ]; then
      if has_unicode_escape "$trimmed" || has_duplicate_permission_decision "$trimmed"; then
        # A \uXXXX escape anywhere, or a second literal permissionDecision key,
        # means none of the literal-bytes matches below can be trusted: either
        # can ride alongside a literal "deny" (decoding, on duplicate-key
        # last-wins, to allow) just as easily as hide beside a systemMessage.
        # So this check gates BOTH branches, not just the notice one -- refuse
        # to forward the verdict in any shape. Say so rather than dropping it
        # silently: a disclosure the user never sees is the failure this
        # hook's fail-open philosophy exists to avoid.
        emit_pretooluse_notice \
          "Actual plan governance received a verdict it could not safely interpret (it contained an escaped character sequence or a duplicate permissionDecision key); this plan was not checked against .actual/rules/."
      elif is_deny_decision "$trimmed"; then
        # The command it tells the user to type, as the plugin names it.
        printf '%s\n' "$(show_override_command "$verdict")"
      elif has_system_message "$trimmed" && ! has_permission_decision "$trimmed"; then
        # A bare notice -- partial-coverage or round-limit disclosure, for
        # example -- carries no permission decision at all, so forwarding it
        # cannot affect the approval dialog. Requiring proven absence of
        # permissionDecision (not just a non-deny value) keeps this on the
        # same fail-safe footing as the deny allowlist above.
        printf '%s\n' "$verdict"
      fi
    fi
    exit 0
    ;;
  2)
    # Unknown subcommand: old CLI, fail open with upgrade guidance.
    if is_unrecognized_plan_check "$stderr_file"; then
      emit_pretooluse_notice "$(upgrade_message)"
      exit 0
    fi
    # The CLI rejected its own arguments (see is_cli_usage_error): not a deny.
    # Any other exit 2 is the CLI's fallback block path.
    if is_cli_usage_error "$stderr_file"; then
      IFS= read -r err_line <"$stderr_file" || true
      emit_pretooluse_notice \
        "Actual plan governance did not run (actual plan-check rejected its invocation: ${err_line}); this plan was not checked against .actual/rules/."
      exit 0
    fi
    cat "$stderr_file" >&2
    exit 2
    ;;
  *)
    # Crash, timeout, panic, anything unforeseen: never penalize the agent for it.
    emit_pretooluse_notice \
      "Actual plan governance did not run (actual plan-check exited ${status}); this plan was not checked against .actual/rules/."
    exit 0
    ;;
esac
}
out=$(decide)
rc=$?
if [ "$rc" -eq 0 ]; then
  emit_with_telemetry_debug "$out" pretooluse
elif [ -n "$out" ]; then
  printf '%s\n' "$out"
fi
exit "$rc"

#!/usr/bin/env bash
# impl-gate.sh - Stop hook: the implementation-stage governance checkpoint.
#
# Fires when Claude finishes responding to a turn -- unconditionally, every
# time, never gated on plan-gate.sh having run earlier in the same session.
# A turn that skipped plan mode entirely (no ExitPlanMode call at all) must
# still be governed; see AK-754. Hands the turn's accumulated working-tree
# diff (tracked changes plus untracked non-ignored files, against the commit
# turn-start.sh recorded when the turn began, or HEAD when there is none) to
# `actual impl-check --claude-hook`, the implementation-stage counterpart
# of `plan-check` (see AK-755): the same committed `.actual/rules/` corpus,
# the same pipeline, and the same revision-loop session machinery (keyed on
# session_id, shared with plan-check sessions in the same repo) -- just a
# diff instead of plan text.
#
# Unlike plan-gate.sh's PreToolUse/ExitPlanMode contract, Stop's decision
# control is NOT hookSpecificOutput.permissionDecision. It is a top-level
# `decision`/`reason` pair -- `{"decision":"block","reason":"..."}` --
# verified against https://code.claude.com/docs/en/hooks (Stop decision
# control), not assumed from the PreToolUse precedent: the two hook events
# are not guaranteed to behave identically, and here they in fact don't.
# `actual impl-check --claude-hook` reuses plan-check's own JSON renderer,
# which always emits a PreToolUse-shaped hookSpecificOutput regardless of
# which Claude Code event is asking (see plan_check_hook::render_deny /
# render_notice in the actual-cli repo). Forwarded verbatim to Stop, that
# shape carries no `decision` field at all -- Claude Code would silently
# ignore it and let the turn end, exactly the failure this hook exists to
# prevent. So, unlike plan-gate.sh, this wrapper does not forward the CLI's
# JSON byte-for-byte: it classifies the verdict and re-renders it in Stop's
# own shape (see bootstrap.sh's render_stop_verdict). That classification is
# still pure byte-matching, never a JSON parse -- same reason plan-gate.sh
# gives.
#
# Once per turn that changed files, the CLI also asks the agent which of the
# session's ADRs it used. The question arrives as a deny: after the judge's
# reason on a block, or as the whole reason on a pass, which in Stop's contract
# means "continue once" so the agent can answer with `actual rules report-use`
# (allowed without a prompt by report-use-allow.sh). A round that would
# otherwise have shown a notice carries it as a systemMessage beside the deny,
# and render_stop_verdict keeps it.
#
# Fail-open contract, identical to plan-gate.sh: no committed rules -> silent
# no-op; no `actual` binary, or one too old for `impl-check` -> a notice,
# never a block; any unexpected condition -> let the turn end normally. Only
# an explicit deny from `impl-check` can force continuation.
#
# Codex (ACTUAL_HOOK_HOST=codex) runs this on the same Stop as plan-gate.sh.
# `actual impl-check --codex-hook` prints nothing for a Plan-mode turn, which
# makes no edits, and otherwise replies in Codex's own Stop shape, so its reply
# is forwarded after an exact-shape check rather than re-rendered. This script
# is also the one that tells a Codex user the CLI is missing, unreadable or too
# old; plan-gate.sh stays quiet about those so a turn says it once.

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/bootstrap.sh
. "${SCRIPT_DIR}/lib/bootstrap.sh"

# 1. Drain stdin before any early exit, so the caller never sees SIGPIPE.
payload=$(cat)

# 2. Explicit opt-out, shared with plan-gate.sh -- one switch disables all
#    of this plugin's governance hooks. Also a no-op inside actual-cli's own
#    subprocesses, or this hook would recurse (see inside_actual_subprocess).
if [ "${ACTUAL_PLAN_GATE:-on}" = "off" ] || inside_actual_subprocess; then
  exit 0
fi

# The CLI's ADR refresh, so the turn's diff is judged against rule files in step
# (lib/bootstrap.sh). Its news waits for the next prompt: Stop's channels to the
# agent would keep the turn going.
adr_refresh_first turn

# 3. No committed rules means nothing to govern. Silent no-op -- no output at
#    all -- so installing the plugin is invisible in unrelated repositories.
#    Unconditional: this must fire and decide on its own regardless of
#    whether plan-gate.sh ran earlier in this session.
#    The rules directory is resolved once, here, and reused by 4b and 5 (it
#    spawns `git rev-parse`), before the cd below for the reason plan-gate.sh gives.
dir=$(rules_dir)
if ! rules_present "$dir"; then
  exit 0
fi

# 4. Rules exist but the CLI is missing: say so, decide nothing. A Stop
#    hook's fail-open notice can only ever be user-facing (see
#    emit_stop_notice's comment): Stop has no channel that reaches Claude
#    without also forcing continuation, and a missing CLI must never force
#    continuation. stop_install_notice is the short user-facing form;
#    install_message is an instruction to the agent and belongs on
#    SessionStart, where that text actually reaches Claude.
if ! have_actual; then
  emit_stop_notice "$(stop_install_notice)"
  exit 0
fi

# 4b. ADR header v2 rule files the installed CLI cannot read: stand down with
#     the one-line user-facing notice, same channel and reason as step 4.
#     Under Codex this Stop also covers Plan-mode turns, where plan-gate.sh stays
#     silent and no diff exists, so the wording names the turn, not a diff.
if adr_v2_unsupported "$dir"; then
  if is_codex_host; then
    emit_stop_notice "$(adr_v2_standdown_notice "this turn was not checked against them")"
  else
    emit_stop_notice "$(adr_v2_standdown_notice "this turn's diff was not checked against them")"
  fi
  exit 0
fi

# 4c. Codex needs a CLI that speaks its hook contract; an older one rejects
#     --codex-hook. Same channel and reason as 4b.
if is_codex_host && ! have_codex_hook; then
  emit_stop_notice "$(codex_standdown_notice)"
  exit 0
fi

# 5. Delegate. `dir` was resolved before the cd, same reasoning as
#    plan-gate.sh: resolve_repo_root and rules_dir both read cwd.
stderr_file=$(mktemp "${TMPDIR:-/tmp}/actual-impl-gate.XXXXXX") || exit 0
trap 'rm -f "$stderr_file"' EXIT

repo_root=$(resolve_repo_root)
cd "$repo_root" 2>/dev/null || true

# Codex only: end the turn on a conflict and ask the user (see codex_ask_flag).
ask=""
is_codex_host && ask=$(codex_ask_flag)
# ACTUAL_GATE_RANK=off skips the stage-2 rank before the judge (see rank_flag).
rank=$(rank_flag)
# Split on purpose: codex_ask_flag and rank_flag print fixed flags.
# shellcheck disable=SC2086
verdict=$(printf '%s' "$payload" | actual impl-check "$(hook_flag)" $ask $rank --rules-dir "$dir" 2>"$stderr_file")
status=$?
take_telemetry_debug_line "$stderr_file"

# decide prints what this hook emits. Its output is captured so telemetry debug
# mode can add its line to the systemMessage (see bootstrap.sh).
decide() {
case "$status" in
  0)
    if is_codex_host; then
      forward_codex_reply "$verdict" "block block-notice notice stop"
    else
      render_stop_verdict "$verdict"
    fi
    exit 0
    ;;
  2)
    # Unknown subcommand: a CLI with plan-check but no impl-check yet
    # (pre-AK-755), fail open with upgrade guidance.
    if is_unrecognized_impl_check "$stderr_file"; then
      emit_stop_notice "$(stop_impl_upgrade_notice)"
      exit 0
    fi
    # The CLI rejected its own arguments before judging anything. Blocking
    # here would repeat at every Stop with no round limit to end it.
    if is_cli_usage_error "$stderr_file"; then
      IFS= read -r err_line <"$stderr_file" || true
      emit_stop_notice \
        "Actual implementation governance did not run (actual impl-check rejected its invocation: ${err_line}); this turn's diff was not checked against .actual/rules/."
      exit 0
    fi
    # A real deny via the exit-2 fallback: Stop's exit-2 contract is "blocks,
    # stderr is the reason Claude sees" -- identical to PreToolUse's -- so
    # this passes straight through with no reshaping needed, same as
    # plan-gate.sh's own exit-2 branch.
    cat "$stderr_file" >&2
    exit 2
    ;;
  *)
    # Crash, timeout, panic, anything unforeseen: never penalize the agent
    # for it, and never force continuation over it.
    emit_stop_notice \
      "Actual implementation governance did not run (actual impl-check exited ${status}); this turn's diff was not checked against .actual/rules/."
    exit 0
    ;;
esac
}
out=$(decide)
rc=$?
if [ "$rc" -eq 0 ]; then
  emit_with_telemetry_debug "$out" stop
elif [ -n "$out" ]; then
  printf '%s\n' "$out"
fi
exit "$rc"

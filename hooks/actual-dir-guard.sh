#!/usr/bin/env bash
# actual-dir-guard.sh - PreToolUse hook on Edit|Write (Claude Code): asks the
# user before the agent edits a file under the repository's .actual/ by hand.
#
# The actual CLI owns .actual/: `actual adr create`, `update`, `delete`,
# `normalize` and `refresh` write the rule files there from the decisions, and
# the sync writes them from Actual AI. A rule file edited by hand is either
# rewritten at the next refresh, or, when it no longer matches its decision,
# left out of step with it, and the checks then judge work against text no
# decision holds. Agents asked to "update the rule" tend to edit the rule file.
#
# So an Edit or Write whose file_path lies under <repo root>/.actual/ gets
# permissionDecision "ask", with a reason that names what to change instead.
# The person still decides: a hand edit they asked for goes ahead on their yes.
# Every other call gets no decision and no output, so Claude Code's normal
# permission flow applies. The session-start context (preflight.sh) says the
# same to the agent up front, which also covers shell commands; this hook only
# sees the file tools.
#
# The ADR refresh runs first, as in every hook but session-end.sh, on a tool
# call's time box. rules-brief.sh runs on the same event, and the refresh's
# per-checkout stamp keeps the two from both spawning it. It reads one field,
# tool_input.file_path, with the scan the other hooks use (never a JSON parser),
# and resolves the repository root only once the path names a .actual/
# directory, so the usual edit costs a string match.
#
# ACTUAL_GUARD_ACTUAL_DIR=off turns it off, for a team that keeps hand-written
# rule files there on purpose; ACTUAL_HOOKS=off turns it off with the rest.
#
# Codex has no permission prompt a hook can raise for apply_patch; there the
# session-start context carries the guidance alone.

set -uo pipefail

SCRIPT_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib/bootstrap.sh
. "${SCRIPT_DIR}/lib/bootstrap.sh"

# Drain stdin before any early exit, so the caller never sees SIGPIPE.
payload=$(cat)

if hooks_off; then
  exit 0
fi

# The CLI's ADR refresh runs first (lib/bootstrap.sh); its news waits for the
# next prompt.
adr_refresh_first tool

if is_codex_host || [ "${ACTUAL_GUARD_ACTUAL_DIR:-on}" = "off" ]; then
  exit 0
fi

file=$(extract_json_string_field "$payload" file_path) || exit 0
[ -n "$file" ] || exit 0
# The value is still JSON-escaped. A path holding an escape can't be read
# reliably without a parser; leave it to the normal flow.
case "$file" in
  *\\*) exit 0 ;;
esac

# The cheap test first: only a path naming a .actual directory goes further.
case "$file" in
  .actual/*|*/.actual/*) ;;
  *) exit 0 ;;
esac

root=$(resolve_repo_root) || exit 0
[ -n "$root" ] || exit 0
case "$file" in
  /*) ;;
  *) file="$(pwd -P 2>/dev/null || printf '%s' "$PWD")/${file}" ;;
esac
# The file may not exist yet (a Write); the nearest directory that does decides
# where it is, as a symlinked checkout names it either way.
dir=${file%/*}
rest=${file##*/}
while [ -n "$dir" ] && [ ! -d "$dir" ]; do
  rest="${dir##*/}/${rest}"
  dir=${dir%/*}
done
dir=$(canonical_dir "${dir:-/}") || exit 0
file="${dir%/}/${rest}"

is_within "${root}/.actual" "${file%/*}" || exit 0

reason="Files under .actual/ are written by the actual CLI, not by hand: each rule file there comes from a decision (docs/adr/ signed out, Actual AI signed in), and a hand edit is overwritten at the next refresh or leaves the checks judging text no decision holds. To change a rule, change its decision: actual adr update, create or delete (the adr-draft skill does this with the user), or edit the decision file under docs/adr/ and run actual adr refresh. Approve only if the user asked for this hand edit."
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"%s"}}\n' \
  "$(json_escape "$reason")"
exit 0

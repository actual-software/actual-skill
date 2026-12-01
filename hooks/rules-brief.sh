#!/usr/bin/env bash
# rules-brief.sh - brief the agent on the rules that govern a file it is working
# on. One script, two registrations in hooks/hooks.json:
#
#   PostToolUse  Read        the main path (below).
#   PreToolUse   Edit|Write  the reminder, for files written without being read
#                            first -- mostly new files from Write (AK-794).
#
# Claude Code requires a Read before an Edit or an overwrite, and PostToolUse
# context lands before the model's next step, so this is the delivery point that
# reaches the agent ahead of its first edit (PreToolUse Edit|Write context only
# arrives with the tool result, after the edit ran). Observed on Claude Code
# 2.1.231; the model applied the context in every test run.
#
# The PreToolUse registration is the fallback that remark implies: its context
# lands with the tool result, after the edit ran, so it can only prompt a
# revision. It costs nothing on a file already briefed, because the CLI keeps
# one once-per-session memory across both events and answers that file with
# silence. It never emits a permissionDecision, and a PreToolUse hook that names
# none neither grants nor blocks: the normal permission flow decides.
#
# This wrapper does only cheap shell checks and then hands the raw hook envelope
# to `actual rules brief --claude-hook`, which resolves the file, ranks the
# governing decisions, and keeps what it has already briefed this session. It
# never parses JSON (see hooks/lib/bootstrap.sh for why).
#
# Advisory by construction, and silent by default: no committed rules, an
# ungoverned file, a crash -- all exit 0 with no output. The one exception is
# an edit (PreToolUse) in a repository with rules whose CLI this plugin cannot
# run on: missing, unable to run, too old (cli_block_message), or refusing this
# plugin's version (exit VERSION_BLOCK_EXIT). That edit is denied with a message
# saying what to fix, as the gates block; after a read the hook stays silent. The only thing ever forwarded is a
# hookSpecificOutput.additionalContext reply for the event this hook was called
# for; any other shape, above all one carrying a permissionDecision, is dropped.
#
# Codex (ACTUAL_HOOK_HOST=codex) has no Read tool and no mod. Its registrations
# in hooks/codex-user-hooks.json are PostToolUse on Bash, where the CLI briefs the
# files a read-only shell command names (`cat`, `sed -n`, `rg` ...), and
# PreToolUse on Edit|Write, the aliases Codex matches apply_patch by, where it
# briefs the files the patch adds or updates. The reply shape is the same, with
# one addition: a leading top-level systemMessage, the one line Codex shows the
# user for a brief (it shows additionalContext to the model only, and there is
# no mod to write a transcript row). ACTUAL_RULES_BRIEF_NOTICE=off asks the CLI
# to leave it out. With no mod to cap a session's briefing, this script passes
# the cap to the CLI (ACTUAL_RULES_BRIEF_MAX_SESSION_CHARS, default 48000),
# together with the tuning variables the mod would otherwise have forwarded.

set -uo pipefail

SCRIPT_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib/bootstrap.sh
. "${SCRIPT_DIR}/lib/bootstrap.sh"

# Drain stdin before any early exit, so the caller never sees SIGPIPE.
payload=$(cat)

# The CLI's ADR refresh runs first (lib/bootstrap.sh), ahead of the stand-downs
# below too: the mod briefs after this hook, so a Read it briefs still gets rule
# files that are in step. A tool call's time box; its news waits for the next
# prompt, since a brief's reply takes nothing beside it. This hook runs on every
# read and never exits 2, so ACTUAL_HOOK_DEBUG (below) traces the step here,
# where a refresh that keeps failing shows on every read.
adr_refresh_first tool
if [ -n "${ACTUAL_HOOK_DEBUG:-}" ]; then
  printf 'actual-rules-brief: refresh state=%s exit=%s root=%s\n' \
    "$ADR_REFRESH_STATE" "${ADR_REFRESH_EXIT:-none}" "${ADR_REFRESH_ROOT:-none}" >&2
fi

# Where the Claude Code mod (hooks/register.js) loads, it briefs Reads, Edits
# and Writes itself, so this hook stands down rather than briefing first --
# settings hooks run before the mod's own brief. The mod cannot simply skip this
# hook without skipping every other hook on the same event too, so it signals
# instead, a different way per event.
#
# PostToolUse: a top-level field on the event it passes down. It cannot be
# forged by content: inside tool_response every quote is escaped, so an
# unescaped `"key":true` can only be structure.
# Codex has no mod, so neither signal applies there: an inherited
# ACTUAL_SKILL_MOD_SESSION belongs to an enclosing Claude Code session.
if ! is_codex_host; then
  case "$payload" in
    *'"actual_rules_brief_by_mod":true'*) exit 0 ;;
  esac
fi

# The event this hook was called for, which the reply must name. Read from the
# envelope rather than assumed, since one script serves both registrations;
# the field is top level, ahead of any tool content that could spell it. An
# envelope naming neither is not one this hook was registered for.
case "$payload" in
  *'"hook_event_name":"PostToolUse"'*|*'"hook_event_name": "PostToolUse"'*) event=PostToolUse ;;
  *'"hook_event_name":"PreToolUse"'*|*'"hook_event_name": "PreToolUse"'*) event=PreToolUse ;;
  *) exit 0 ;;
esac

# PreToolUse: ACTUAL_SKILL_MOD_SESSION, which the mod sets to its session id
# before this hook runs, so the hook inherits it. A field cannot ride this
# event: the only thing the mod can change is the tool's arguments, and those
# are what the permission check judges -- auto mode's classifier refuses to
# judge a Write carrying one it does not know, so the Write never runs. The
# value is compared, not just tested: a `claude` started from inside a session
# inherits the variable under a session id of its own. The id is the first
# top-level session_id, and a content-spelled one cannot match: inside a
# string its quotes are escaped. The mod has no way to deny an edit, so this
# hook still does that when the CLI cannot govern (below), and briefs nothing.
mod_briefs=0
if [ "$event" = PreToolUse ] && [ -n "${ACTUAL_SKILL_MOD_SESSION:-}" ] && ! is_codex_host; then
  sid_re='"session_id": ?"([^"\\]+)"'
  if [[ $payload =~ $sid_re ]] && [ "${BASH_REMATCH[1]}" = "$ACTUAL_SKILL_MOD_SESSION" ]; then
    mod_briefs=1
  fi
fi

# Three switches, because they answer different questions. hooks_off is the
# master off switch every hook in this plugin honours. brief_off turns off
# briefing alone, for reads or for writes, leaving the plan and Stop gates
# running: briefing is the only hook here that fires on every read, so it is
# the only one whose cost a user might want to drop without giving up the
# checks that block. A PreToolUse call is a write (Edit or Write, and Codex's
# apply_patch), a PostToolUse one a read (Read, and Codex's shell reads). A
# read with its briefing off exits here; a write with its briefing off goes on
# to the block below, which a briefing switch never turns off, and briefs
# nothing.
# Also a no-op inside actual-cli's own subprocesses (see
# inside_actual_subprocess). Briefing cannot recurse the way impl-gate.sh does
# -- it spawns no judge -- but a judge subprocess reads files constantly, so
# every one of those Reads would spawn a CLI this hook has no reason to run,
# and each brief it forwarded would land in the judge's own context as
# additionalContext. A conformance judge must weigh the rules it was given,
# not rules a hook injected into it mid-prompt.
if hooks_off; then
  exit 0
fi
if [ "$event" = PostToolUse ] && brief_off read; then
  exit 0
fi

# Resolve the repo root ONCE and derive everything else from it. The gates call
# rules_present, rules_dir and resolve_repo_root separately and pay for three
# `git rev-parse` spawns; on a 200-second plan or Stop boundary that is noise,
# but this hook runs on every single Read inside a 2-second timeout, and a git
# spawn measured ~12ms here against a warm checkout. Resolve before the cd, for
# the reason plan-gate.sh gives: root resolution reads cwd, so moving first
# would ask the question from a different place than rules_present answers it.
# The refresh step asked the same question from the same place, unless
# ACTUAL_RULES_DIR named its root, so its answer stands.
repo_root=${ADR_REFRESH_REPO_ROOT:-$(resolve_repo_root)}
dir=$(rules_dir "$repo_root")

if ! rules_present "$dir"; then
  exit 0
fi

# The version is cached, so this spawns nothing after the first call.
if block=$(cli_block_message "$dir"); then
  [ "$event" = PreToolUse ] && emit_version_block PreToolUse "$block"
  exit 0
fi

# The mod briefs this edit; briefing switched off for writes turns the brief
# off but not the block above.
if [ "$mod_briefs" = 1 ] || { [ "$event" = PreToolUse ] && brief_off write; }; then
  exit 0
fi

stderr_file=$(mktemp "${TMPDIR:-/tmp}/actual-rules-brief.XXXXXX") || exit 0
trap 'rm -f "$stderr_file"' EXIT

cd "$repo_root" 2>/dev/null || true

# `--repo` states the root rather than letting the CLI infer it. Without it
# the root comes from the envelope's `cwd`, which follows the agent's `cd`, so
# after `cd apps/actual` every file was placed against that subdirectory: ones
# inside it matched against repository-relative globs, ones outside it refused
# as not under the root. `$repo_root` is resolved above, before the cd, by the
# same `resolve_repo_root` the gates use, so both paths name one root.
# Codex's flags. Each tuning variable is passed on only when it is a plain
# number, so a typo cannot make the CLI reject the call and silence every brief.
# The session cap defaults to the mod's 48000; 0 turns briefing off.
codex_flags=()
if is_codex_host; then
  cap=${ACTUAL_RULES_BRIEF_MAX_SESSION_CHARS:-48000}
  is_count "$cap" || cap=48000
  codex_flags=(--max-session-chars "$cap")
  is_count "${ACTUAL_RULES_BRIEF_LIMIT:-}" && codex_flags+=(--limit "$ACTUAL_RULES_BRIEF_LIMIT")
  is_count "${ACTUAL_RULES_BRIEF_RULES_PER_DECISION:-}" \
    && codex_flags+=(--rules-per-decision "$ACTUAL_RULES_BRIEF_RULES_PER_DECISION")
  is_count "${ACTUAL_RULES_BRIEF_MAX_CHARS:-}" && codex_flags+=(--max-chars "$ACTUAL_RULES_BRIEF_MAX_CHARS")
  is_score "${ACTUAL_RULES_BRIEF_MIN_SCORE:-}" && codex_flags+=(--min-score "$ACTUAL_RULES_BRIEF_MIN_SCORE")
  [ "${ACTUAL_RULES_BRIEF_NOTICE:-on}" = "off" ] && codex_flags+=(--no-brief-notice)
fi

# "${codex_flags[@]}" on an empty array is an unbound-variable error under
# `set -u` on bash 3.2, hence the ${...+...} form.
reply=$(printf '%s' "$payload" | actual rules brief "$(hook_flag)" ${codex_flags[@]+"${codex_flags[@]}"} --repo "$repo_root" --rules-dir "$dir" 2>"$stderr_file")
status=$?
take_telemetry_debug_line "$stderr_file"

# Silence is the whole contract here: on stdout a brief that never arrives
# looks exactly like a file with no rules. The CLI separates the two on stderr
# as `no-brief=<token>`; this hook does not act on it, but the debug stream
# below carries it, so a quiet read can be explained -- and a PostToolUse
# hook that hits its timeout is cancelled with its output discarded and nothing
# shown to anyone, so there is normally no thread to pull at all. ACTUAL_HOOK_DEBUG
# is the thread: it echoes the CLI's exit status and stderr to this hook's own
# stderr, which Claude Code surfaces under `claude --debug`. Diagnostic only --
# it never touches stdout, never changes a forwarding decision, and never
# changes the exit status, so a debugging session governs exactly as a normal
# one does.
if [ -n "${ACTUAL_HOOK_DEBUG:-}" ]; then
  printf 'actual-rules-brief: exit=%s rules-dir=%s\n' "$status" "$dir" >&2
  [ -s "$stderr_file" ] && sed 's/^/actual-rules-brief: cli-stderr: /' "$stderr_file" >&2
  printf 'actual-rules-brief: cli-stdout: %s\n' "$reply" >&2
fi

if [ "$status" -eq "$VERSION_BLOCK_EXIT" ] && [ "$event" = PreToolUse ]; then
  emit_version_block PreToolUse "$(version_refusal "$stderr_file")"
  exit 0
fi

# Any other failure is silence, but for telemetry debug mode's line when the
# run recorded an event.
if [ "$status" -ne 0 ]; then
  emit_with_telemetry_debug "" stop
  exit 0
fi

trimmed=${reply#"${reply%%[![:space:]]*}"}
trimmed=${trimmed%"${trimmed##*[![:space:]]}"}

# Forward only the one allowlisted shape: a compact object whose sole content is
# additionalContext for the event this hook was called for. The CLI echoes the
# envelope's event, so a reply naming the other one is a CLI out of step with
# its input and is dropped like any other surprise. Matching the exact bytes (rather than
# blocklisting fields) keeps every unrecognized shape -- an added decision,
# updatedInput, a permissionDecision, garbage -- on the silent side. The escape
# and duplicate-key guards are the same ones the gates use: they defend the
# literal-bytes match against \uXXXX spellings.
#
# The opening and closing bytes alone are NOT enough to pin the shape, because
# a reply can close hookSpecificOutput early, append whatever it likes, and
# still end in "}} by finishing on a nested object:
#
#   {"hookSpecificOutput":{...,"additionalContext":"x"},"continue":false,"k":{"a":"b"}}
#
# That decodes to continue:false, which halts the agent outright -- worse than
# the permissionDecision case the guards above target. So the span between the
# prefix and the final "}} is also required to be a single JSON string: strip
# the escape pairs a decoder would consume (backslash pairs first, then escaped
# quotes, the same order json_escape writes them) and refuse anything with a
# quote left over, since that quote can only be the string's own terminator and
# therefore means structure follows it. Together with the \uXXXX guard -- which
# rules out a quote spelled \u0022 that this scan cannot see -- the allowlist
# admits exactly the one shape its name claims.
prefix="{\"hookSpecificOutput\":{\"hookEventName\":\"${event}\",\"additionalContext\":\""

# Codex: the CLI may put the user's line first, as
#
#   {"systemMessage":"...","hookSpecificOutput":{...same as above...}}
#
# Peel it off and check it is a single JSON string, then check what is left as
# the shape above. The separator is found by its first occurrence, which is the
# real one: it holds `,"`, and inside a JSON string every quote is escaped, so
# the message cannot spell it. The guards below run on the whole reply, notice
# included, and on success the whole reply is forwarded. Claude Code's reply
# never carries the line, so there a reply that does is dropped as before.
whole=$trimmed
notice_prefix='{"systemMessage":"'
if is_codex_host && [ "${trimmed#"$notice_prefix"}" != "$trimmed" ]; then
  separator="\",${prefix#\{}"
  after=${trimmed#"$notice_prefix"}
  notice=${after%%"$separator"*}
  # A message ending in an unpaired backslash would escape the quote that is
  # meant to close it, so the reply would not decode the way it was split.
  unpaired=${notice//\\\\/}
  if [ "$notice" = "$after" ] || [ -z "$notice" ] || [ "${unpaired%\\}" != "$unpaired" ] \
     || ! is_single_json_string "$notice" "" 0; then
    [ -n "${ACTUAL_HOOK_DEBUG:-}" ] && \
      printf 'actual-rules-brief: dropped (systemMessage is not a single JSON string)\n' >&2
    emit_with_telemetry_debug "" stop
    exit 0
  fi
  trimmed="${prefix}${after#*"$separator"}"
fi

if [ "${trimmed#"$prefix"}" != "$trimmed" ] \
   && [ "${trimmed%\"\}\}}" != "$trimmed" ] \
   && ! has_permission_decision "$whole" \
   && ! has_unicode_escape "$whole" \
   && ! has_duplicate_permission_decision "$whole"; then
  if ! is_single_json_string "$trimmed" "$prefix" 3; then
    [ -n "${ACTUAL_HOOK_DEBUG:-}" ] && \
      printf 'actual-rules-brief: dropped (content is not a single JSON string)\n' >&2
    emit_with_telemetry_debug "" stop
    exit 0
  fi
  forward="$whole"
elif [ -n "${ACTUAL_HOOK_DEBUG:-}" ] && [ -n "$trimmed" ]; then
  printf 'actual-rules-brief: dropped (reply is not the allowlisted shape)\n' >&2
fi
# A top-level systemMessage beside the allowlisted object is this hook's own
# text, added only in telemetry debug mode.
emit_with_telemetry_debug "${forward:-}" stop
exit 0

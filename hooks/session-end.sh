#!/usr/bin/env bash
# SessionEnd has a short shutdown budget. The CLI only spools and starts its
# detached uploader; no installation, version probe or network wait belongs here.
# That is why this is the one hook that doesn't run the CLI's ADR refresh first
# (lib/bootstrap.sh): signed in it waits on Actual AI, nothing reads the rule
# files after it in this session, and the next session start refreshes before
# anything else.
set -uo pipefail

SCRIPT_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib/bootstrap.sh
. "${SCRIPT_DIR}/lib/bootstrap.sh"

payload=$(cat)
if [ "${ACTUAL_PLAN_GATE:-on}" = "off" ] || inside_actual_subprocess \
   || ! rules_present "$(rules_dir)" || ! have_actual; then
  exit 0
fi
printf '%s' "$payload" 2>/dev/null | actual __session-ended >/dev/null 2>&1
exit 0

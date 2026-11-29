#!/bin/bash
# Kinglet's CI runner, started nightly by launchd (Mac, job ios) or a systemd timer
# (Linux, job rust). Usage: scripts/ci/run.sh rust|ios
#
# Runs from a CI clone of this repository at $CI_HOME/kinglet. It first moves that clone
# to the newest main and starts again from the new copy of itself, so a change to CI
# takes effect the next night. A commit that already passed is not tested again for 7
# days (KINGLET_CI_FORCE=1 tests anyway).
#
# Writes $CI_HOME/logs/<time>-<job>.log and $CI_HOME/reports/<time>-<job>.md, and copies
# the report to $CI_HOME/reports/latest-<job>.md. Every run writes a report, skipped or
# not, so a missing report means CI did not run.
set -uo pipefail

JOB="${1:?usage: run.sh rust|ios}"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# shellcheck source=lib.sh
source "$HERE/lib.sh"

STAMP="${KINGLET_CI_STAMP:-$(date +%Y-%m-%d_%H%M)}"
mkdir -p "$CI_HOME/reports" "$CI_HOME/logs"
LOG="$CI_HOME/logs/$STAMP-$JOB.log"
REPORT="$CI_HOME/reports/$STAMP-$JOB.md"
LAST_PASS="$CI_HOME/last-pass-$JOB"

report() {  # report RESULT [DETAILS]
    {
        echo "# Kinglet CI: $JOB on $(hostname -s), $STAMP"
        echo
        echo "- Result: **$1**"
        echo "- kinglet: $(git -C "$REPO" log -1 --format='%h %s' 2>/dev/null)"
        [ -n "${2:-}" ] && printf '%s\n' "$2"
    } >"$REPORT"
    cp "$REPORT" "$CI_HOME/reports/latest-$JOB.md"
}

if [ "${KINGLET_CI_UPDATED:-0}" != 1 ]; then
    if ! { git -C "$REPO" fetch --quiet origin main &&
           git -C "$REPO" reset --quiet --hard FETCH_HEAD; } >"$LOG" 2>&1; then
        report "FAIL (could not fetch kinglet)" "$(printf '\n```\n%s\n```' "$(tail -20 "$LOG")")"
        exit 1
    fi
    KINGLET_CI_UPDATED=1 KINGLET_CI_STAMP="$STAMP" exec "$0" "$@"
fi

COMMIT="$(git -C "$REPO" rev-parse HEAD)"
if [ "${KINGLET_CI_FORCE:-0}" != 1 ] && [ -f "$LAST_PASS" ] &&
   [ "$(cat "$LAST_PASS")" = "$COMMIT" ] && [ -n "$(find "$LAST_PASS" -mtime -7)" ]; then
    report "SKIPPED (passed on $(date -r "$LAST_PASS" +%F), nothing new)"
    exit 0
fi

START=$(date +%s)
"$HERE/$JOB.sh" >>"$LOG" 2>&1
STATUS=$?
MINUTES=$(( ($(date +%s) - START + 59) / 60 ))

STEPS="$(sed -n 's/^=== CI-RESULT /- /p' "$LOG")"
SUMMARY="$(grep -E '^(test result:|\*\* (TEST|BUILD) (SUCCEEDED|FAILED))|Test run with [0-9]+ tests|skipped\.$' "$LOG" | sed 's/^/    /')"
DETAILS="$(printf -- '- Time: %s min\n- Log: %s\n\n## Steps\n%s\n\n## Test summaries\n%s' \
    "$MINUTES" "$LOG" "$STEPS" "$SUMMARY")"

LIVE=""  # ios only; the live server never decides PASS or FAIL
grep -q '^=== CI-RESULT live-server FAIL' "$LOG" && LIVE=", live server FAIL: app or server, see log"
grep -q '^=== CI-RESULT live-server down' "$LOG" && LIVE=", live server down"

if [ "$STATUS" = 0 ]; then
    # Not marked as passed while the live server is unchecked, so the next night tries again.
    [ -z "$LIVE" ] && echo "$COMMIT" >"$LAST_PASS"
    report "PASS$LIVE" "$DETAILS"
else
    report "FAIL$LIVE" "$DETAILS$(printf '\n\n## End of log\n```\n%s\n```' "$(tail -60 "$LOG")")"
fi
exit "$STATUS"

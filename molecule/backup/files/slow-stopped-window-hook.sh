#!/bin/sh
# The rsync before-match hook for the stopped-window time-limit case: it touches STUB_SLOW_MARKER and then sleeps
# for STUB_SLOW_SECONDS seconds (default 30) while the backup script runs the stopped-window copy. It closes its
# own standard output and error before sleeping, so a script that stops rsync alone still gets the copy's pipe
# closed and does not wait for this sleep. The backup script must find rsync by name on PATH.
set -eu

marker="${STUB_SLOW_MARKER:?}"
seconds="${STUB_SLOW_SECONDS:-30}"

: > "${marker}"
exec >/dev/null 2>&1
sleep "${seconds}"

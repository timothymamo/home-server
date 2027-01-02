#!/bin/sh
# The rsync before-match hook for the stopped-window kill-after case: it touches STUB_SLOW_MARKER, ignores TERM,
# closes its own standard output and error and sleeps for STUB_SLOW_SECONDS seconds (default 60) as the sleep
# itself, so the script's timeout has to KILL the stopped-window copy's process group after its kill-after delay.
# The backup script must find rsync by name on PATH.
set -eu

marker="${STUB_SLOW_MARKER:?}"
seconds="${STUB_SLOW_SECONDS:-60}"

trap '' TERM
: > "${marker}"
exec >/dev/null 2>&1
exec sleep "${seconds}"

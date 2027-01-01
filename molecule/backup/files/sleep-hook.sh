#!/bin/sh
# The rsync stub's before-match hook for the signal-cleanup case: it touches STUB_SLEEP_MARKER so the case knows
# the matching rsync call has started, then sleeps STUB_SLEEP_SECONDS so the case can signal the backup script
# while pass 2 is running with the services stopped. The backup script must find rsync by name on PATH.
set -eu

marker="${STUB_SLEEP_MARKER:?}"
seconds="${STUB_SLEEP_SECONDS:?}"

: > "${marker}"
sleep "${seconds}"

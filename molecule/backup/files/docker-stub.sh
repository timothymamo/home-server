#!/bin/sh
# The docker stub for the backup scenario's quiesce cases: it records its argv, one line per call, to the file
# named by STUB_RECORD and succeeds. STUB_DOCKER_STOP_TOUCH names a file it creates on a compose stop, so a case
# can make findmnt fail from the check after the stops without guessing a call number. STUB_DOCKER_STOP_SLEEP
# makes each compose stop sleep that many seconds before returning, so a case can push the stops past
# BACKUP_QUIESCE_MAX. STUB_DOCKER_RESTART_MARKER names a file it creates on a compose restart and
# STUB_DOCKER_RESTART_WAIT_FILE a file it waits for (at most 30 s, polling every 0.05 s) before the restart
# returns, so a case can send a second signal while the backup script is restarting a service without a fixed
# sleep. The backup script must find docker by name on PATH, so putting this stub first on PATH records the
# compose stop and start commands without Docker running in the container.
set -eu

if [ -z "${STUB_RECORD:-}" ]; then
  echo "docker stub: STUB_RECORD is not set" >&2
  exit 1
fi

{
  printf 'docker'
  for argument in "$@"; do
    printf ' %s' "$argument"
  done
  printf '\n'
} >> "$STUB_RECORD"

if [ -n "${STUB_DOCKER_STOP_TOUCH:-}" ]; then
  for argument in "$@"; do
    if [ "${argument}" = "stop" ]; then
      : > "${STUB_DOCKER_STOP_TOUCH}"
    fi
  done
fi

if [ -n "${STUB_DOCKER_STOP_SLEEP:-}" ]; then
  for argument in "$@"; do
    if [ "${argument}" = "stop" ]; then
      sleep "${STUB_DOCKER_STOP_SLEEP}"
    fi
  done
fi

if [ -n "${STUB_DOCKER_RESTART_MARKER:-}" ] || [ -n "${STUB_DOCKER_RESTART_WAIT_FILE:-}" ]; then
  for argument in "$@"; do
    if [ "${argument}" = "restart" ]; then
      if [ -n "${STUB_DOCKER_RESTART_MARKER:-}" ]; then
        : > "${STUB_DOCKER_RESTART_MARKER}"
      fi
      if [ -n "${STUB_DOCKER_RESTART_WAIT_FILE:-}" ]; then
        waited=0
        while [ ! -e "${STUB_DOCKER_RESTART_WAIT_FILE}" ]; do
          if [ "${waited}" -ge 600 ]; then
            echo "docker stub: timed out waiting for ${STUB_DOCKER_RESTART_WAIT_FILE}" >&2
            exit 1
          fi
          sleep 0.05
          waited=$((waited + 1))
        done
      fi
    fi
  done
fi

# 0014. Run the host on plain Debian 13 rather than DietPi

- Status: **Proposed. This is a decision for the maintainer**; the recommendation is Debian 13.
- Date: 2026-12-23

## Context

The host runs DietPi, a Debian derivative with its own installer (`dietpi.txt`), its own software catalogue
(`dietpi-software`) and its own scripts in `/boot/dietpi`, which the old dotfiles call (the login banner, the
`PATH`). The new roles manage files DietPi's tools also manage (SSH settings, the swap file, logging,
`/etc/fstab`), and the molecule instances are Debian trixie containers
([ADR 0013](0013-test-the-roles-with-molecule-in-containers.md)).

## Decision

**Recommended: reinstall the host with plain Debian 13 (trixie), minimal, with an SSH server, and let the
roles do everything DietPi's scripts did.**

## Alternatives considered

- **Keep DietPi.** No reinstall, and DietPi's tuning for small machines. But its tools rewrite files the roles
  manage (DietPi's logging default even removes `rsyslog`, which fail2ban's sshd jail needs), the tests run on
  Debian, not DietPi, and its scripts are one more thing outside the repository.
- **Ubuntu Server.** Well supported, but snap-based defaults and a different release cycle from the test image.

## Consequences

- The cut-over ([plan-12](../../prds/plan-12-cut-over-and-decommission.md)) is a reinstall, not an in-place
  conversion; the services' data comes back from the NAS.
- The dotfiles lose DietPi's login banner and paths.
- If the maintainer keeps DietPi, this record is rewritten to that choice before it is accepted, and the
  `packages` role must undo DietPi's logging default.

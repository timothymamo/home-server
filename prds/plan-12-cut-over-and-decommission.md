# PRD plan-12: Cut-over to the new setup and decommissioning of the old one

**Status:** Draft
**Issue:** none yet. Opened when the maintainer accepts the plan (issue #2); the file is then renamed
`<n>-cut-over-and-decommission.md` ([prds/README.md](README.md#migration-plan)).

## Problem

Every role and stack exists and is tested, but the host still runs the old setup. Moving it is a reinstall
([ADR 0014](../docs/adr/0014-run-the-host-on-debian-rather-than-dietpi.md), if accepted), a restore of the
services' data, and checks that each service came back; then the old repository must stop being a way to
configure the host.

## Outcome

The host runs Debian (or DietPi, per D3) configured only by this repository through `ansible-pull`, every
service of the old Compose file runs in its stack with its data, the old repository is archived with a pointer
here, and every credential that was ever in it or on the old host is rotated.

## Scope

| | In scope | Out of scope |
|---|---|---|
| Runbook | `docs/guides/cut-over.md`: final backup, reinstall, bootstrap, restore of `/srv/appdata` from the NAS, service checks, rollback | Automating the reinstall |
| Data | Restore of the old `config/` copy into `/srv/appdata/<service>` with owners fixed | Media on the NAS (untouched) |
| Old repository | A README pointing here; archiving it on GitHub (the maintainer) | Rewriting its history |
| Credentials | A rotation checklist (the maintainer) | |
| Project | CLAUDE.md's status from planning to live; the PRDs moved to `prds/done/` | |

## Acceptance criteria

- [ ] Given `docs/guides/cut-over.md`, then it lists every service of the old Compose file with the check
  that shows it works, and a rollback (re-run the old scripts from the last NAS copy) for each step before
  the old disk is wiped.
- [ ] Then the guide's restore step maps each old `config/<service>` folder to `/srv/appdata/<service>`.
- [ ] The maintainer's apply: every check in the guide passes on the host, a run of `ansible-pull` after the
  cut-over reports no change, and the night's backup completes.
- [ ] The maintainer's step: the old repository is archived, and every credential on the rotation checklist
  is rotated.

## Milestones

1. [ ] The cut-over guide (docs).
2. [ ] The cut-over itself (the maintainer, on the host).
3. [ ] Status updates: CLAUDE.md, the README, `prds/done/`.

## Decisions and open questions

- A maintenance window: the services are down from the final backup until the restore.
- The credential rotation checklist is given to the maintainer outside the repository; it is not committed.

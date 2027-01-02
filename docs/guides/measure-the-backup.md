# Measure the backup

Goal: the nightly backup's numbers on the host before and after
[#155](https://github.com/timothymamo/home-server/issues/155) (its flags, excludes and two passes, and
[#174](https://github.com/timothymamo/home-server/issues/174)'s short stopped window), the old
copies of the excluded caches removed from the NAS, and the numbers on #155 for the transport decision. Why:
[Backup](../design/ownership.md#backup).

## Before you start

- [ ] The host is cut over and its nightly backup runs ([Cut over from the old setup](cut-over.md)).
- [ ] You can `ssh <admin>@<host>` and `sudo -i` there.
- [ ] Type real values for `<...>`, never a shell variable.

| Placeholder | What to type |
|---|---|
| `<admin>`, `<host>` | The admin user and the host's name (`homeserver`) |
| `<backup_destination>` | The `BACKUP_DESTINATION=` value step 1 prints |

## 1. Before: measure with the old flags

Do this while the host still runs the backup from before #155 (no `/etc/home-server/backup-exclude`), right
after a backup that completed.

- [ ] Count the files, and the folders that hold most of them.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  find /srv/appdata -xdev -type f | wc -l
  find /srv/appdata -xdev -type f | cut -d/ -f4 | sort | uniq -c | sort -rn | head
  sed -n 's/^BACKUP_DESTINATION=//p' /etc/home-server/backup.env   # <backup_destination>
  ```
- [ ] Count what the old flags would change on the NAS copy, and of which kind (`.f..t......` a time, `.f...p.....`
  a mode, `.f....og...` an owner and group, `>f` a copy).
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  rsync -n --itemize-changes --archive --delete --numeric-ids --no-devices --no-specials --exclude=/.home-server-executables /srv/appdata/ <backup_destination>/ | wc -l
  rsync -n --itemize-changes --archive --delete --numeric-ids --no-devices --no-specials --exclude=/.home-server-executables /srv/appdata/ <backup_destination>/ | cut -c1-11 | sort | uniq -c | sort -rn | head
  ```
- [ ] Read how long the last run took.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  journalctl -u home-server-backup --since yesterday | grep -E 'started$|stopping|copy complete|backup (finished|failed)'
  ```
- [ ] Write the numbers down.

## 2. Apply #155

- [ ] Merge the PR; the next pull run applies it, or start one ([How ansible-pull runs](ansible-pull.md#1-start-a-run)).
- [ ] Check the exclude file and its key.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  stat -c '%U:%G %a' /etc/home-server/backup-exclude     # root:root 600
  cat /etc/home-server/backup-exclude                    # the backup_exclude paths
  grep BACKUP_EXCLUDE_FILE /etc/home-server/backup.env   # BACKUP_EXCLUDE_FILE=/etc/home-server/backup-exclude
  ```

## 3. After: measure with the new flags

Do this after the first nightly backup with #155 applied (or start one: `systemctl start home-server-backup`).

- [ ] Read pass 1's duration, the stopped-window copy's (`pass 1 re-copy of <n> changed files`), and how long
  the services were stopped.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  systemctl status home-server-backup --no-pager | head -5                # inactive, the last run succeeded
  journalctl -u home-server-backup --since yesterday | grep -E 'pass 1 (started|ended)|re-copy|copies nothing again|stopped for|copy complete|backup (finished|failed)'
  ```
  The `stopped for <n> s` line should show seconds, well under `BACKUP_QUIESCE_MAX`.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  grep BACKUP_QUIESCE_MAX /etc/home-server/backup.env   # BACKUP_QUIESCE_MAX=300
  ```
- [ ] Look for a run stopped at the time limit.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  journalctl -u home-server-backup --since '7 days ago' | grep 'stopped for BACKUP_QUIESCE_MAX'
  ```
  No line: every stopped window ended in time. A line: that run failed with the services restarted; add the
  night's re-copy count and the `stopped for` line to step 5's numbers on #174.
- [ ] Look for a large re-copy.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  journalctl -u home-server-backup --since yesterday | grep 'warning: the re-copy lists'
  ```
  No line: the re-copy was small. A line names how many files changed during pass 1: the services stayed
  stopped while rsync matched that many rules, so add the count and the re-copy's duration to step 5's
  numbers on #155.
- [ ] Count what the new flags would still change (right after a completed backup: few lines, only files the
  running services wrote since).
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  rsync -n --itemize-changes --recursive --links --times --omit-dir-times --modify-window=1 --no-perms --no-owner --no-group --no-devices --no-specials --exclude=/.home-server-executables --exclude-from=/etc/home-server/backup-exclude --delete /srv/appdata/ <backup_destination>/ | wc -l
  rsync -n --itemize-changes --recursive --links --times --omit-dir-times --modify-window=1 --no-perms --no-owner --no-group --no-devices --no-specials --exclude=/.home-server-executables --exclude-from=/etc/home-server/backup-exclude --delete /srv/appdata/ <backup_destination>/ | cut -c1-11 | sort | uniq -c | sort -rn | head
  ```

## 4. Remove the excluded caches from the NAS copy

The backup never deletes an excluded path from the NAS copy, so the copies from before #155 stay, and a
restore brings them back, until you remove them. For each default line of `/etc/home-server/backup-exclude`,
check what is there (a cache, a codec, a log or ESPHome's build folder, nothing else), then remove it. Type only
`<backup_destination>`. Each path has two blocks: run the check, read its output, and run the `rm` block only
once the check shows what you expect. A line you added yourself needs its own check and `rm` blocks, written out
the same way.

- [ ] Check Plex's `Cache/`: its size, and cache files only.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  du -sh "<backup_destination>/plex/Library/Application Support/Plex Media Server/Cache"
  ls -A "<backup_destination>/plex/Library/Application Support/Plex Media Server/Cache" | head
  ```
- [ ] Once the check shows what you expect, remove it.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  rm -r --one-file-system -- "<backup_destination>/plex/Library/Application Support/Plex Media Server/Cache"
  ```
- [ ] Check Plex's `Codecs/`: its size, and codec files only.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  du -sh "<backup_destination>/plex/Library/Application Support/Plex Media Server/Codecs"
  ls -A "<backup_destination>/plex/Library/Application Support/Plex Media Server/Codecs" | head
  ```
- [ ] Once the check shows what you expect, remove it.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  rm -r --one-file-system -- "<backup_destination>/plex/Library/Application Support/Plex Media Server/Codecs"
  ```
- [ ] Check Plex's `Crash Reports/`: its size, and crash reports only.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  du -sh "<backup_destination>/plex/Library/Application Support/Plex Media Server/Crash Reports"
  ls -A "<backup_destination>/plex/Library/Application Support/Plex Media Server/Crash Reports" | head
  ```
- [ ] Once the check shows what you expect, remove it.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  rm -r --one-file-system -- "<backup_destination>/plex/Library/Application Support/Plex Media Server/Crash Reports"
  ```
- [ ] Check Plex's `Logs/`: its size, and log files only.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  du -sh "<backup_destination>/plex/Library/Application Support/Plex Media Server/Logs"
  ls -A "<backup_destination>/plex/Library/Application Support/Plex Media Server/Logs" | head
  ```
- [ ] Once the check shows what you expect, remove it.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  rm -r --one-file-system -- "<backup_destination>/plex/Library/Application Support/Plex Media Server/Logs"
  ```
- [ ] Check ESPHome's `.esphome/`: its size, and build files only.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  du -sh "<backup_destination>/esphome/config/.esphome"
  ls -A "<backup_destination>/esphome/config/.esphome" | head
  ```
- [ ] Once the check shows what you expect, remove it.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  rm -r --one-file-system -- "<backup_destination>/esphome/config/.esphome"
  ```
- [ ] The next backup's log shows no error and copies none of them back.
  ```
  # new host (ssh <admin>@<host>), as root (sudo -i)
  journalctl -u home-server-backup -n 40 --no-pager   # backup finished
  ls -d "<backup_destination>/plex/Library/Application Support/Plex Media Server/"{Cache,Codecs,"Crash Reports",Logs} "<backup_destination>/esphome/config/.esphome"   # No such file or directory, five times
  ```

## 5. Report the numbers

- [ ] Comment on #155 with step 1's and step 3's numbers: files, the two `wc -l` counts, pass 1, the re-copy
  (and its count, when step 3 found the large re-copy warning), the time the services were stopped. They
  decide whether a different transport (an rsync daemon or SSH on the NAS)
  is worth its own PR ([why it waits](../design/ownership.md#backup)).
- [ ] When step 3 found a run stopped at the time limit, comment on #174 with its lines.

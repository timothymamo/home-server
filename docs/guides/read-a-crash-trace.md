# Read the trace of a crash

Goal: after the host froze, reset or rebooted on its own, find what it left: the journal of the boot that
ended, the panic message pstore kept, and any hardware error. Why it leaves these:
[The packages role's crash traces](../design/roles-and-playbooks.md#the-packages-roles-crash-traces).

## Before you start

- [ ] The host runs the `packages` role with the crash traces of
      [#178](https://github.com/timothymamo/home-server/issues/178).
- [ ] You can `ssh <admin>@<host>` and `sudo -i` there.
- [ ] Type real values for `<...>`, never a shell variable.

| Placeholder | What to type |
|---|---|
| `<admin>`, `<host>` | The admin user and the host's name (`homeserver`) |
| `<boot>` | The boot to read: `-1` for the one before this, `-2` for the one before that |
| `<folder>` | A folder under `/var/lib/systemd/pstore`, named by the time of its crash: the newest one |
| `<switch>` | The variable of the panic at fault: `packages_kernel_panic_on_oops`, `packages_kernel_softlockup_panic` or `packages_kernel_hardlockup_panic` |

## 1. Break a reboot loop

Only when the host panics and reboots again soon after each boot.

- [ ] At the GRUB menu, select the Debian entry and press `e`.
- [ ] At the end of the line that starts with `linux`, add one option. For a loop of lockups (`soft lockup` or
      `hard LOCKUP`, not an oops), add this one: both lockup detectors stay off, and every other sysctl still
      applies.
  ```
  nowatchdog
  ```
  For any other loop (an oops), add this one instead. It skips every `sysctl.d` file for this boot, Debian's
  hardening defaults too (`fs.protected_*`, `rp_filter`, `sysrq`).
  ```
  systemd.mask=systemd-sysctl.service
  ```
  A `sysctl.*` option on the kernel command line would not help: systemd-sysctl applies the drop-in after it.
- [ ] Press `Ctrl-x` to boot. The option holds for this boot alone; the next boot, without it, has the panic
      sysctls again.
- [ ] Before the next ansible-pull run, set `<switch>: 0` in `inventories/home/host_vars/homeserver/main.yml`
      in a commit of your own, so the pull writes the drop-in without that panic. Never in the sops file: the
      switches are neither secret nor real data.
- [ ] As soon as that ansible-pull run has applied the fix, reboot without the option. With
      `systemd.mask=systemd-sysctl.service` the host runs without its hardening sysctls until then.
- [ ] Read the trace as the steps below say.

## 2. Read the end of the boot that crashed

- [ ] List the boots, and find the one that ended when the host crashed.
  ```
  # on the host, as root (sudo -i)
  journalctl --list-boots | tail -n 5
  ```
- [ ] Read its last lines: a panic, an oops, `soft lockup` or `hard LOCKUP`, or the entries just stopping.
  ```
  journalctl -b <boot> -e
  journalctl -b <boot> -p warning --no-pager | tail -n 50
  ```

## 3. Read the panic message pstore kept

- [ ] List what systemd-pstore moved there at this boot; each crash is a folder named by its time.
  ```
  ls -lR /var/lib/systemd/pstore
  ```
- [ ] Read the newest one: the kernel log up to the panic.
  ```
  less /var/lib/systemd/pstore/<folder>/dmesg.txt
  ```
- [ ] Nothing there: check that the backend was loaded and that systemd-pstore ran.
  ```
  cat /sys/module/pstore/parameters/backend      # efi_pstore
  systemctl status systemd-pstore.service
  ```
- [ ] Check that systemd-pstore moved every record: `/sys/fs/pstore` is empty after boot.
  ```
  ls /sys/fs/pstore
  ```
- [ ] Not empty: count the records still held in EFI variables.
  ```
  ls /sys/firmware/efi/efivars | grep -ci dump
  ```

## 4. Read the hardware errors

- [ ] Show rasdaemon's counts, then each error it logged.
  ```
  ras-mc-ctl --summary
  ras-mc-ctl --errors
  ```
- [ ] Look for a Boot Error Record the firmware left.
  ```
  dmesg | grep -i BERT
  journalctl -b <boot> | grep -iE 'mce|hardware error|aer'
  ```

## 5. Keep what you found

- [ ] Copy what you found into the issue that tracks the crashes, with the boot's date and time.

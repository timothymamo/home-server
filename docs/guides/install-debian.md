# Install Debian on the host

How the maintainer installs Debian 13 (trixie) on the host
([ADR 0014](../adr/0014-run-the-host-on-debian-rather-than-dietpi.md)) with as few manual steps as possible:
the manual work comes first (filling in the preseed and writing the USB stick), the installer then runs on
its own, and the last step is running `bootstrap/bootstrap.sh`, after which everything comes from
ansible-pull ([Bootstrap a host](bootstrap-a-host.md)). Only the maintainer does this, on the host; no agent
runs it. `bootstrap/preseed.cfg` and `bootstrap/bootstrap.sh` exist (the script came with
[#5](../../prds/5-bootstrap-and-ansible-pull.md)).

## Why a preseed

Debian's installer reads its answers from a preseed file, and that is the one automated-install method its
netinst image supports without extra tooling: no other image to build or trust, and the same file works from
the USB stick and over the network. (Cloud images with cloud-init skip the installer but need a disk image
written by hand to the mini-PC's disk; FAI or a PXE server is more than one host needs.) The preseed answers
every question, so after the boot menu the install needs no keyboard.

The preseed deliberately stops short of the bootstrap: it **downloads** `bootstrap.sh` by commit and never
runs it, so the maintainer checks it against their own clone of the repository and reads it before it runs
as root, as the old setup's `wget ... | bash` never allowed.

## What is automated and what stays manual

| Step | Who | Why |
|---|---|---|
| Fill in the preseed (commit SHA, SSH key, host name, disk, admin user and password hash, time zone, locale) | **Manual**, once per install | The values are the maintainer's choice and real data; the filled-in copy is never committed |
| Download and verify the Debian netinst image | **Manual** | A signature check by the maintainer, on their own machine |
| Put the preseed in the image, or serve it on the LAN | **Manual**, a few commands below | It holds a password hash and real data, so it is built where the maintainer keeps them |
| Write the USB stick | **Manual** | Physical |
| Firmware: boot order, boot from USB, Secure Boot | **Manual** | Firmware settings are outside any installer; Debian boots with Secure Boot on |
| A fixed address for the host (a DHCP reservation) | **Manual**, on the router | The router is outside the repository |
| Language, network, mirror, accounts, partitioning, packages, boot loader | **Automated** by the preseed | |
| The SSH key in `authorized_keys`, root locked, SSH password logins refused | **Automated** by the preseed's late command | |
| Downloading `bootstrap.sh` by commit to `/root/bootstrap.sh` | **Automated** by the preseed | |
| Checking the host's SSH key fingerprint on the console before the first `ssh` | **Manual** | Nothing else proves the first connection reaches the host |
| Copying the age identity to the host (a reinstall) | **Manual**: one copy, streamed over `ssh` into memory (tmpfs, `/dev/shm`) | It must never be on the USB stick, the LAN server or in a file on a disk on the way |
| Checking `bootstrap.sh` against your own clone and reading it | **Manual** | The point of not piping it into a shell |
| Running `bootstrap.sh`, registering a new age identity, `bootstrap.sh --pull` | **Manual** ([Bootstrap a host](bootstrap-a-host.md)) | The trust step: the host will run `main` as root from here on |
| The router's port forwards | **Manual**, at the cut-over ([#16](../../prds/16-cut-over-and-decommission.md)) | The [security model's list](../design/security-model.md#the-routers-port-forwards) |
| Users, SSH, packages, dotfiles, mounts, backup, Docker, the stacks | **Automated** by ansible-pull | Everything after the bootstrap |

## 1. Fill in the preseed

Copy `bootstrap/preseed.cfg` to a folder of your own **outside the repository** and fill in every value its
header marks FILL IN. The filled-in copy holds a password hash and real data: never commit it, and delete it
(and wipe the stick, or stop the web server) once the install is done.

- **`sha=`**: the full 40-character SHA of a commit on `main` you have reviewed, whose `bootstrap/bootstrap.sh`
  you will run. Never a tag (it can be moved) or a short SHA. Take it from your own clone, and check that it is
  on `main`: GitHub serves a fork's commit from the same `raw.githubusercontent.com` URL, so a SHA alone does
  not prove the commit was reviewed.

  ```bash
  git fetch origin && git rev-parse origin/main     # or the SHA of the reviewed commit you want
  git merge-base --is-ancestor <sha> origin/main && echo on-main   # must print on-main
  ```

- **`key=`**: your SSH public key, one line, without its comment (the part after the key), the same key as
  `ssh_authorized_keys`.
- **The admin user**: `passwd/username`, and `passwd/user-password-crypted`, a hash, never a password:

  ```bash
  mkpasswd -m yescrypt          # from the whois package; type the password, paste the hash
  ```

  Use the same hash as `users_admin_password_hash` in the secrets, so the `users` role changes nothing.
- **Host name and domain**: `netcfg/get_hostname`, `netcfg/get_domain` and `netcfg/hostname`.
- **The disk**: `partman-auto/disk`, by its stable name under `/dev/disk/by-id/` (from `ls -l /dev/disk/by-id/`
  in a live system, or the disk's model and serial). **Everything on that disk is erased.** Put the same path in
  `grub-installer/bootdev`, so the boot loader goes on that disk and never on the USB stick.
- **Time zone and locale**: `time/zone`, `debian-installer/locale`, `keyboard-configuration/xkb-keymap`.

The late command first writes the sshd drop-in that refuses password and root logins, then stops the install
with an error while `sha`, `key` or the password hash is still a placeholder; an unfilled disk stops
partitioning before anything is written. After such an error, **reinstall** with a corrected preseed: never
choose to continue from the installer's menu, which would leave a host without its key or its bootstrap
script.

### How the admin user's password is handled

The preseed gives the admin user a **password hash**, not a password and not an empty one: root is locked
(`passwd/root-login false`, no root password), so the admin user is the only way to `sudo`, and `sudo` asks
for that password from the first boot (the old setup's passwordless `sudo`, defect 3, never exists). SSH
accepts only the key from the first boot: the late command writes
`/etc/ssh/sshd_config.d/10-home-server.conf` (no root login, no password login, `AllowUsers` the admin user),
the file the `ssh` role takes over. The alternative, no password at all with key-only SSH, would need a
passwordless `sudo` rule until the `users` role set a password, which is the defect the migration fixes.

## 2. Get the Debian image

Download the Debian 13 amd64 netinst image, `SHA512SUMS` and `SHA512SUMS.sign` from
`https://www.debian.org/CD/netinst/`, and verify them with Debian's CD signing key:

```bash
gpg --keyserver keyring.debian.org --recv-keys <fingerprint from https://www.debian.org/CD/verify>
gpg --verify SHA512SUMS.sign SHA512SUMS
sha512sum --ignore-missing -c SHA512SUMS
```

## 3. Get the preseed to the installer

Two ways; pick one.

### (a) Built into the image's initrd

The installer reads `/preseed.cfg` from its initrd before it asks anything, so the whole install, including
the language and the network, is automatic. On your own machine (with `xorriso`, `cpio` and `gzip`), in an
empty folder holding the netinst image and your filled-in `preseed.cfg`:

```bash
iso=debian-13.x.y-amd64-netinst.iso          # the image you verified
mkdir work
xorriso -osirrox on -indev "$iso" -extract /install.amd work/install.amd
chmod -R u+w work/install.amd
for initrd in work/install.amd/initrd.gz work/install.amd/gtk/initrd.gz; do
  gunzip "$initrd"
  echo preseed.cfg | cpio -H newc -o -A -F "${initrd%.gz}"
  gzip "${initrd%.gz}"
done
xorriso -indev "$iso" -outdev home-server-preseed.iso \
  -map work/install.amd/initrd.gz /install.amd/initrd.gz \
  -map work/install.amd/gtk/initrd.gz /install.amd/gtk/initrd.gz \
  -boot_image any replay
```

`-boot_image any replay` keeps the image's BIOS and UEFI boot records, so the result boots like the original.
Write it to the stick (check the device name first; everything on it is erased):

```bash
lsblk                                         # find the stick, e.g. /dev/sdX
sudo cp home-server-preseed.iso /dev/sdX && sync
```

Boot the host from the stick and choose **Install** (or **Graphical install**). Nothing else is asked.

### (b) Served over HTTP on the LAN

The stick holds the plain netinst image, and the installer fetches the preseed from a machine on the LAN,
here `192.0.2.10`. Serve a folder that holds **only** the filled-in `preseed.cfg`, only for the install, as
your own user (no `sudo`: port 8000 needs no root), and stop the server right after: the file holds a password
hash, and plain HTTP shows it to the LAN.

```bash
md5sum preseed-only/preseed.cfg                     # note it for the boot line
python3 -m http.server 8000 --bind 192.0.2.10 --directory preseed-only   # Ctrl-C when done
sudo cp debian-13.x.y-amd64-netinst.iso /dev/sdX && sync
```

Boot the host from the stick, choose **Advanced options → Automated install**, or edit the **Install** entry
(`e` in the UEFI menu, `Tab` in the BIOS one) and add to its kernel line:

```text
auto=true priority=critical url=http://192.0.2.10:8000/preseed.cfg preseed/url/checksum=<md5 from above> hostname=homeserver domain=home.arpa
```

The network comes up before the preseed is read, so the host name and domain are on the boot line too, and
the language and keyboard take the installer's defaults until the preseed's values apply. The checksum
makes the installer refuse a file changed on the way.

## 4. After the install

The host reboots into Debian.

### Check the host key before the first connection

A freshly installed host has new SSH host keys, and nothing yet vouches for them: never accept the first
fingerprint `ssh` shows without checking it. Log in **on the host's console** as the admin user and read the
fingerprint:

```bash
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

Then, from your own machine (on a reinstall, first drop the old host's key, which no longer matches):

```bash
ssh-keygen -R homeserver              # a reinstall only
ssh admin@homeserver                  # compare the ED25519 fingerprint with the console's; answer yes only if equal
sudo ls -l /root/bootstrap.sh         # downloaded, not run
```

If the fingerprints differ, answer no and find out why before anything else reaches the host.

### Check the installer's logs for the password hash

The installer keeps its logs in `/var/log/installer`, and the preseed's answers can end up there with the
admin user's password hash. Look, and remove any file that holds it (or make it `0600`, root's alone):

```bash
sudo grep -rl 'user-password-crypted' /var/log/installer
sudo grep -rlF '$y$' /var/log/installer
# for each file listed:
sudo rm <file>                        # or: sudo chmod 0600 <file>
```

### Copy the age identity

On a **reinstall**, the host's age identity already exists, backed up in your 1Password: put it on the host
with one copy, streamed over `ssh` into the host's memory (tmpfs, `/dev/shm`), never into a file on a disk on
the way (not your own machine's, not the host's), the USB stick or the LAN server. The target is
`/etc/home-server/age.key`, owner root, mode `0400`, in `/etc/home-server`, owner root, mode `0700`
([#8](../../prds/8-secrets-backend.md)). With root SSH refused, it goes through `/dev/shm` for a moment.
tmpfs can be swapped out (the install keeps its swap volume), so the key's protection at rest is the host's
disk itself, which holds its plaintext copy in `/etc/home-server/age.key` anyway:

```bash
# on your own machine: from 1Password straight into the host's memory, never into a file or the terminal
op document get '<age identity item>' --vault '<vault>' \
  | ssh admin@homeserver 'rm -f /dev/shm/age.key; umask 077; install -m 0400 /dev/stdin /dev/shm/age.key'
# on the host:
sudo install -d -o root -g root -m 0700 /etc/home-server
sudo install -o root -g root -m 0400 /dev/shm/age.key /etc/home-server/age.key
rm -f /dev/shm/age.key
```

The remote command first removes whatever is at `/dev/shm/age.key`, so it never writes through a file or
symlink left there. If any step fails, run `rm -f /dev/shm/age.key` on the host (or reboot it) before you
try again.

On a **new host**, skip this: there is no identity yet, and this version of `bootstrap.sh` creates none. The
key step, which creates it and prints its public key for `.sops.yaml`, arrives with
[#8](../../prds/8-secrets-backend.md); you then save a copy of the new identity in your 1Password as its
backup, as [Bootstrap a host](bootstrap-a-host.md#steps) (step 6) says.

## 5. Run the bootstrap

The last step here, and step 2 of [Bootstrap a host](bootstrap-a-host.md#steps) (its step 1, logging in, you
have done): check `/root/bootstrap.sh`
against your own clone, read it, and run it as root. From then on, everything comes from ansible-pull.

```bash
# on your own machine, in your clone of the repository:
git fetch origin
git merge-base --is-ancestor <sha> origin/main && echo on-main   # the preseed's SHA; must print on-main
git show <sha>:bootstrap/bootstrap.sh | sha256sum
# on the host; must print the same value:
sudo sha256sum /root/bootstrap.sh
```

Optionally, pin the commit you checked, so the script installs that commit rather than whatever `main` holds
by then: `HOME_SERVER_REF=` and the full SHA, at the start of the line, with no space around `=`, no quotes and
no trailing space (the script checks the whole file against the grammar in
[the ansible-pull guide](ansible-pull.md#pin-a-commit-and-roll-back) and refuses anything else before it
installs anything). Then run it:

```bash
# on the host, as root (sudo -i), optionally:
install -d -o root -g root -m 0700 /etc/home-server
echo 'HOME_SERVER_REF=<sha>' > /etc/home-server/pull.env
# then:
bash /root/bootstrap.sh
```

It prints the commit it installed; that covers only this first step. Its second step, `bootstrap.sh --pull`,
checks the ref out again and prints it: unpinned, it runs whatever `main` holds at that moment.
[Bootstrap a host](bootstrap-a-host.md#steps) (steps 3 and 7) says how to check that commit and pin it.

## Afterwards

- Delete the filled-in preseed and the built image, and wipe the stick or stop the web server.
- The admin user, its key, the sshd drop-in and the packages are now the roles' (#6): a later run changes
  nothing when the values match the preseed's, and puts them back if they drift.

# Install Debian on the host

Goal: Debian 13 (trixie) on the host from the preseed, with SSH and `/root/bootstrap.sh` downloaded, ready for
[Bootstrap a host](bootstrap-a-host.md). Why: [installing from a preseed](../design/ansible-pull-flow.md#installing-from-a-preseed).

## Before you start

- [ ] On the Mac: your clone of this repository and Docker Desktop.
- [ ] A USB stick you can erase, and the host's console (screen and keyboard).
- [ ] A reinstall: the host's age identity is in your 1Password.
- [ ] In the Mac's terminal, run `setopt interactivecomments` (or put it in `~/.zshrc`).

| Placeholder | What to type |
|---|---|
| `<clone>` | Your clone of this repository on the Mac |
| `<iso>` | The netinst image's file name, the second field step 2's `grep` prints after `<sha512>` (its checksum): `debian-13.x.y-amd64-netinst.iso` |
| `<fingerprint>` | The Debian CD signing key's fingerprint, from <https://www.debian.org/CD/verify> |
| `<key file>` | The file you saved the key into from <https://www.debian.org/CD/verify>, if step 2's `curl` fails |
| `<sha>` | The full 40-character SHA of the reviewed commit on `main` whose `bootstrap.sh` you will run |
| `<admin>` | The admin user (`passwd/username` in the preseed) |
| `<host>` | The host's name, as the Mac reaches it (`homeserver`) |
| `<diskN>` | The USB stick's disk, as `diskutil list` names it (`disk4`) |
| `<age identity item>`, `<vault>` | The 1Password item and vault holding the host's age identity |
| `<old user>`, `<old host>` | A reinstall: the user and name you reach the running host with |
| `<your key>` | Your SSH key's file name in `~/.ssh` (`id_ed25519`) |
| `<model>`, `<serial>` | The host disk's model and serial, from its label or as step 3's `ls` prints them |

`<file>`: each file the `grep`s before it print.

## 1. Install the tools on the Mac

- [ ] Install GnuPG, xorriso, age, yq and the 1Password CLI, and sign in.
  ```
  # Mac
  brew install gnupg xorriso age yq
  brew install --cask 1password-cli
  op signin
  ```

- [ ] Install the pinned `sops` as [Add a secret](add-a-secret.md#1-set-up-your-mac) says.

## 2. Download and verify the Debian image

- [ ] Download the checksums, their signature and the image.
  ```
  # Mac
  mkdir -p ~/home-server-install && cd ~/home-server-install
  curl -fLO https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/SHA512SUMS
  curl -fLO https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/SHA512SUMS.sign
  grep -- ' debian-[0-9.]*-amd64-netinst\.iso$' SHA512SUMS   # prints <sha512>  <iso>
  curl -fLO https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/<iso>
  ```

- [ ] Verify the key, the signature and the image; on any other result, delete the files and start again.
  ```
  # Mac
  cd ~/home-server-install
  curl -fsSL 'https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x<fingerprint>' | gpg --import   # imports "Debian CD signing key"
  gpg --fingerprint <fingerprint>                  # the fingerprint on the web page
  gpg --verify SHA512SUMS.sign SHA512SUMS          # "Good signature from Debian CD signing key"
  grep -- " <iso>\$" SHA512SUMS | shasum -a 512 -c # <iso>: OK
  ```

- [ ] If the `curl` fails: save the key from <https://www.debian.org/CD/verify> into `~/home-server-install`,
  import it, then compare the fingerprint and carry on with `gpg --verify` as above.
  ```
  # Mac
  cd ~/home-server-install
  gpg --import <key file>
  gpg --fingerprint <fingerprint>                  # the fingerprint on the web page
  ```

## 3. Fill in the preseed

- [ ] Pick `<sha>`, a reviewed commit on `main`, never a tag or a short SHA.
  ```
  # Mac
  cd <clone>
  git fetch origin && git rev-parse origin/main   # or the reviewed commit you want
  git merge-base --is-ancestor <sha> origin/main && echo on-main   # prints on-main
  ```

- [ ] Copy the preseed out of the repository (never commit the copy) and open it.
  ```
  # Mac
  cp <clone>/bootstrap/preseed.cfg ~/home-server-install/preseed.cfg
  nano ~/home-server-install/preseed.cfg
  ```

- [ ] `sha='...'` in the late command: `<sha>`.
- [ ] `key='...'` in the late command: your SSH public key without its comment (the key of `ssh_authorized_keys`).
  ```
  # Mac
  cut -d' ' -f1,2 ~/.ssh/<your key>.pub
  ```

- [ ] `passwd/username`: `<admin>`.
- [ ] `passwd/user-password-crypted`: the same yescrypt hash as `users_admin_password_hash` in the secrets (a
  hash, never a password). The first ansible-pull run sets the admin password from the secrets, so a hash that
  differs from the preseed's breaks `sudo` right after bootstrap. To make a new one:
  ```
  # Mac
  docker run --rm -it debian:trixie sh -c 'apt-get update -qq && apt-get install -qq -y whois >/dev/null && mkpasswd -m yescrypt'
  ```

- [ ] Prove the hash matches the password: paste the hash, then type the password; neither is shown. It prints
  the hash's length, `73` for yescrypt (else the paste was cut), and `match`; anything else: make the hash again.
  ```
  # Mac
  docker run --rm -it debian:trixie perl -e 'system("stty", "-echo"); print STDERR "hash: "; chomp(my $h = <STDIN>); print STDERR "\npassword: "; chomp(my $p = <STDIN>); system("stty", "echo"); print STDERR "\n"; print length($h), " ", (crypt($p, $h) eq $h ? "match" : "no match"), "\n"'
  # 73 match
  ```

- [ ] Put the same hash in the secrets **before** you build the image, in this order: set
  `users_admin_password_hash` in `inventories/home/host_vars/homeserver/secrets.sops.yaml` in a PR of your own
  ([Add a secret](add-a-secret.md)); merge it; only then go on to step 4.
- [ ] Put the hash in the preseed's `passwd/user-password-crypted` line, then check it equals the merged
  secret's without printing either: it prints only `same` or `different`.
  ```
  # Mac
  cd <clone>
  git switch main && git pull --ff-only
  a=$(awk '$2 == "passwd/user-password-crypted" {print $4}' ~/home-server-install/preseed.cfg | shasum -a 256)
  b=$(printf '%s\n' "$(sops decrypt --extract '["users_admin_password_hash"]' inventories/home/host_vars/homeserver/secrets.sops.yaml)" | shasum -a 256)
  [ "$a" = "$b" ] && echo same || echo different   # same
  unset a b
  ```

- [ ] `netcfg/get_hostname`, `netcfg/hostname`, `netcfg/get_domain`: the host name and domain.
- [ ] `partman-auto/disk` **and** `grub-installer/bootdev`: the same `/dev/disk/by-id/` path of the host's disk
  (a blank machine: `nvme-<model>_<serial>`). **Everything on it is erased.**
  ```
  # old host (ssh <old user>@<old host>), a reinstall
  ls -l /dev/disk/by-id/ | grep -v -- -part
  ```

- [ ] `time/zone`, `debian-installer/locale`, `keyboard-configuration/xkb-keymap`.
- [ ] Check no placeholder is left.
  ```
  # Mac
  grep -nE 'CHANGEME-|FULL_COMMIT_SHA|AAAA\.\.\.example' ~/home-server-install/preseed.cfg   # prints nothing
  ```

## 4. Build the preseeded image

- [ ] Append `preseed.cfg` to both initrds and build `home-server-preseed.iso`.
  ```
  # Mac
  cd ~/home-server-install
  mkdir work
  xorriso -osirrox on -indev <iso> -extract /install.amd work/install.amd
  chmod -R u+w work/install.amd
  echo preseed.cfg | cpio -o -H newc | gzip -9 > preseed.cpio.gz
  cat preseed.cpio.gz >> work/install.amd/initrd.gz
  cat preseed.cpio.gz >> work/install.amd/gtk/initrd.gz
  xorriso -indev <iso> -outdev home-server-preseed.iso \
    -map work/install.amd/initrd.gz /install.amd/initrd.gz \
    -map work/install.amd/gtk/initrd.gz /install.amd/gtk/initrd.gz \
    -boot_image any replay
  ```

## 5. Write the USB stick

- [ ] Find the stick's disk (external, physical, its size), write the image and eject (macOS "not readable":
  **Ignore**). **Everything on the stick is erased.**
  ```
  # Mac
  diskutil list
  diskutil info /dev/<diskN>   # the stick: its size and media name
  diskutil unmountDisk /dev/<diskN>
  sudo dd if=$HOME/home-server-install/home-server-preseed.iso of=/dev/r<diskN> bs=4m
  diskutil eject /dev/<diskN>
  ```

## 6. Install

- [ ] **router admin page**: reserve a fixed DHCP address for the host's network card.
- [ ] Host firmware: boot from USB first; Secure Boot stays on.
- [ ] Boot the stick, choose **Install** (or **Graphical install**); the host reboots into Debian.
- [ ] A `home-server preseed:` error or a stop at partitioning: never continue from the menu; fix step 3, redo
  from step 4.

## 7. Check the host key

- [ ] On the console, log in as `<admin>` and read the fingerprint.
  ```
  # new host console
  ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
  ```

- [ ] Connect (a reinstall: forget the old key first); answer `yes` only if the ED25519 fingerprint equals the
  console's, else `no` and stop.
  ```
  # Mac
  ssh-keygen -R <host>        # a reinstall
  ssh <admin>@<host>
  ```

- [ ] Check the script is downloaded (not run).
  ```
  # new host (ssh <admin>@<host>)
  sudo ls -l /root/bootstrap.sh
  ```

## 8. Remove the password hash from the installer's logs

- [ ] Remove (or `chmod 0600`) each file listed, then list again.
  ```
  # new host (ssh <admin>@<host>)
  sudo grep -rl 'user-password-crypted' /var/log/installer
  sudo grep -rlF '$y$' /var/log/installer
  sudo rm <file>                        # or: sudo chmod 0600 <file>
  # both greps again: print nothing, or only 0600 files
  ```

## 9. Copy the age identity

- [ ] A reinstall only (a new host: [Bootstrap a host](bootstrap-a-host.md#4-back-up-and-register-a-new-age-identity)).
  Stream it into the host's memory, never into a file or the terminal.
  ```
  # Mac
  op document get '<age identity item>' --vault '<vault>' \
    | ssh <admin>@<host> 'rm -f /dev/shm/age.key; umask 077; install -m 0400 /dev/stdin /dev/shm/age.key'
  ```

- [ ] Install it as root's and remove the memory copy; on any failure, `rm -f /dev/shm/age.key` (or reboot) and
  redo this step.
  ```
  # new host (ssh <admin>@<host>)
  sudo install -d -o root -g root -m 0700 /etc/home-server
  sudo install -o root -g root -m 0400 /dev/shm/age.key /etc/home-server/age.key
  rm -f /dev/shm/age.key
  sudo stat -c '%U %a %n' /etc/home-server /etc/home-server/age.key   # root 700, root 400
  ```

## 10. Bootstrap

- [ ] Follow [Bootstrap a host](bootstrap-a-host.md) from its step 1.

## Afterwards

- [ ] Delete the working folder.
  ```
  # Mac
  rm -r ~/home-server-install
  ```

- [ ] Find the stick again in `diskutil list` (external, physical, its size; its number can differ from step
  5's), then zero and erase it. **Everything on that disk is overwritten.**
  ```
  # Mac
  diskutil list
  diskutil info /dev/<diskN>   # the stick: its size and media name
  diskutil zeroDisk /dev/<diskN>
  diskutil eraseDisk FAT32 STICK MBRFormat /dev/<diskN>
  ```

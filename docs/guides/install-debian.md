# Install Debian on the host

Goal: Debian 13 (trixie) installed on the host from the preseed, with SSH and `/root/bootstrap.sh` downloaded,
ready for [Bootstrap a host](bootstrap-a-host.md). Why it works this way:
[installing from a preseed](../design/ansible-pull-flow.md#installing-from-a-preseed).

## Before you start

- [ ] Your clone of this repository is on the Mac.
- [ ] Docker Desktop runs on the Mac (for `mkpasswd`, step 3).
- [ ] You have a USB stick you can erase, and the host's console (screen and keyboard).
- [ ] A reinstall: the host's age identity is in your 1Password.

| Placeholder | What to type |
|---|---|
| `<clone>` | Your clone of this repository on the Mac |
| `<iso>` | The netinst image's file name, as step 2 prints it: `debian-13.x.y-amd64-netinst.iso` |
| `<fingerprint>` | The Debian CD signing key's fingerprint, from <https://www.debian.org/CD/verify> |
| `<sha>` | The full 40-character SHA of the reviewed commit on `main` whose `bootstrap.sh` you will run |
| `<admin>` | The admin user (`passwd/username` in the preseed) |
| `<host>` | The host's name, as the Mac reaches it (`homeserver`) |
| `<diskN>` | The USB stick's disk, as `diskutil list` names it (`disk4`) |
| `<age identity item>`, `<vault>` | The 1Password item and vault holding the host's age identity |

## 1. Install the tools on the Mac

- [ ] Install GnuPG, xorriso and age, and the 1Password CLI; sign in to `op`.

  ```
  # Mac
  brew install gnupg xorriso age
  brew install --cask 1password-cli
  op signin
  ```

- [ ] Install `sops`, the release `bootstrap/bootstrap.sh` pins, as
  [Add a secret](add-a-secret.md#your-own-machine) says.

## 2. Download and verify the Debian image

- [ ] Download the checksums and their signature, and find the image's name.

  ```
  # Mac
  mkdir -p ~/home-server-install && cd ~/home-server-install
  curl -fLO https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/SHA512SUMS
  curl -fLO https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/SHA512SUMS.sign
  grep -- '-amd64-netinst.iso$' SHA512SUMS      # <iso> is the name it prints: debian-13.x.y-amd64-netinst.iso
  ```

- [ ] Download the image.

  ```
  # Mac
  cd ~/home-server-install
  curl -fLO https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/<iso>
  ```

- [ ] Fetch Debian's CD signing key, and check its fingerprint equals the one on
  <https://www.debian.org/CD/verify>.

  ```
  # Mac
  gpg --keyserver keyring.debian.org --recv-keys <fingerprint>
  gpg --fingerprint <fingerprint>                  # the same fingerprint as the web page
  ```

- [ ] Check the signature, then the image's SHA-512.

  ```
  # Mac
  cd ~/home-server-install
  gpg --verify SHA512SUMS.sign SHA512SUMS          # "Good signature from Debian CD signing key"
  grep -- " <iso>\$" SHA512SUMS | shasum -a 512 -c # <iso>: OK
  ```

  Anything else: stop, delete the files and download them again.

## 3. Fill in the preseed

- [ ] Pick `<sha>`: a reviewed commit on `main` (never a tag or a short SHA). It must print `on-main`.

  ```
  # Mac
  cd <clone>
  git fetch origin && git rev-parse origin/main   # or the SHA of the reviewed commit you want
  git merge-base --is-ancestor <sha> origin/main && echo on-main
  ```

- [ ] Copy the preseed out of the repository and open it. Never commit this copy.

  ```
  # Mac
  cp <clone>/bootstrap/preseed.cfg ~/home-server-install/preseed.cfg
  nano ~/home-server-install/preseed.cfg
  ```

- [ ] `sha='...'` in the late command: `<sha>`.
- [ ] `key='...'` in the late command: your SSH public key without its comment, the same key as
  `ssh_authorized_keys`. This prints it:

  ```
  # Mac
  cut -d' ' -f1,2 ~/.ssh/<your key>.pub
  ```

- [ ] `passwd/username`: `<admin>`.
- [ ] `passwd/user-password-crypted`: a yescrypt hash, equal to `users_admin_password_hash` in the secrets.
  To make a new one (type the password twice, paste the hash it prints):

  ```
  # Mac
  docker run --rm -it debian:trixie sh -c 'apt-get update -qq && apt-get install -qq -y whois >/dev/null && mkpasswd -m yescrypt'
  ```

- [ ] `netcfg/get_hostname`, `netcfg/hostname` and `netcfg/get_domain`: the host name and domain.
- [ ] `partman-auto/disk` **and** `grub-installer/bootdev`: the same `/dev/disk/by-id/` path of the host's
  disk. **Everything on it is erased.** On the old host (a reinstall) this lists them; on a blank machine,
  use the disk's model and serial (`nvme-<model>_<serial>`):

  ```
  # old host (ssh <old user>@<old host>)
  ls -l /dev/disk/by-id/ | grep -v -- -part
  ```

- [ ] `time/zone`, `debian-installer/locale`, `keyboard-configuration/xkb-keymap`.
- [ ] Check no placeholder is left: it prints nothing.

  ```
  # Mac
  grep -nE 'CHANGEME|FULL_COMMIT_SHA|AAAA\.\.\.example' ~/home-server-install/preseed.cfg
  ```

## 4. Build the preseeded image

- [ ] Put `preseed.cfg` into both initrds of the image, and build `home-server-preseed.iso`.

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

- [ ] Plug in the stick and find its disk (`/dev/<diskN>`, external, physical). Check the size: everything on
  it is erased.

  ```
  # Mac
  diskutil list
  ```

- [ ] Write the image, then eject. If macOS says the disk is not readable, choose **Ignore**.

  ```
  # Mac
  diskutil unmountDisk /dev/<diskN>
  sudo dd if=$HOME/home-server-install/home-server-preseed.iso of=/dev/r<diskN> bs=4m
  diskutil eject /dev/<diskN>
  ```

## 6. Install

- [ ] **router admin page**: DHCP → reserve a fixed address for the host's network card.
- [ ] Host firmware: boot from USB first; leave Secure Boot on.
- [ ] Boot the host from the stick and choose **Install** (or **Graphical install**). Nothing else is asked;
  the host reboots into Debian.
- [ ] If the installer stops with a `home-server preseed:` error or at partitioning: never continue from its
  menu. Fix the preseed (step 3) and start again from step 4.

## 7. Check the host key

- [ ] On the host's console, log in as `<admin>` and read the host key's fingerprint.

  ```
  # new host console
  ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
  ```

- [ ] A reinstall: forget the old host key.

  ```
  # Mac
  ssh-keygen -R <host>
  ```

- [ ] Connect, and answer `yes` only if the ED25519 fingerprint equals the console's. If it differs, answer
  `no` and stop until you know why.

  ```
  # Mac
  ssh <admin>@<host>
  ```

- [ ] Check the script is there (downloaded, not run).

  ```
  # new host (ssh <admin>@<host>)
  sudo ls -l /root/bootstrap.sh
  ```

## 8. Remove the password hash from the installer's logs

- [ ] List the files that hold it.

  ```
  # new host (ssh <admin>@<host>)
  sudo grep -rl 'user-password-crypted' /var/log/installer
  sudo grep -rlF '$y$' /var/log/installer
  ```

- [ ] Remove each file listed (or make it root's alone), then run the two `grep`s again: they print nothing
  (or only `0600` files).

  ```
  # new host (ssh <admin>@<host>)
  sudo rm <file>                        # or: sudo chmod 0600 <file>
  ```

## 9. Copy the age identity

A reinstall only; on a new host skip this ([Bootstrap a host](bootstrap-a-host.md#4-back-up-and-register-a-new-age-identity)
backs up the new one).

- [ ] Stream it from 1Password into the host's memory. Never into a file or the terminal.

  ```
  # Mac
  op document get '<age identity item>' --vault '<vault>' \
    | ssh <admin>@<host> 'rm -f /dev/shm/age.key; umask 077; install -m 0400 /dev/stdin /dev/shm/age.key'
  ```

- [ ] Install it as root's `/etc/home-server/age.key` and remove the memory copy.

  ```
  # new host (ssh <admin>@<host>)
  sudo install -d -o root -g root -m 0700 /etc/home-server
  sudo install -o root -g root -m 0400 /dev/shm/age.key /etc/home-server/age.key
  rm -f /dev/shm/age.key
  sudo stat -c '%U %a %n' /etc/home-server /etc/home-server/age.key   # root 700, root 400
  ```

- [ ] If any of it failed: run `rm -f /dev/shm/age.key` on the host (or reboot it), then start this step
  again.

## 10. Bootstrap

- [ ] Follow [Bootstrap a host](bootstrap-a-host.md) from its step 1.

## 11. Clean up

- [ ] Delete the filled-in preseed and the built image.

  ```
  # Mac
  rm -r ~/home-server-install
  ```

- [ ] Wipe the stick.

  ```
  # Mac
  diskutil list
  diskutil eraseDisk FAT32 STICK MBRFormat /dev/<diskN>
  ```

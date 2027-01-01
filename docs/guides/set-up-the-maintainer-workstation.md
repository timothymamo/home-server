# Set up the maintainer's workstation

Goal: the Mac signs every commit with an SSH key held in 1Password, GitHub shows those commits as Verified,
and ssh uses 1Password's agent for every host except those that set their own key or a password. Why: only
the maintainer's signed, reviewed commits reach `main`, which the host applies
([trust boundary](../design/security-model.md#trust-boundary-and-its-preconditions)).

## Before you start

- [ ] The 1Password app on the Mac, and an SSH key item in it (ed25519) for signing; the host's login key may
  be the same item or another.
- [ ] Your GitHub account's verified e-mail address, the one git writes as `user.email`.
- [ ] In the Mac's terminal, run `setopt interactivecomments` (or put it in `~/.zshrc`).

| Placeholder | What to type |
|---|---|
| `<signing key>` | The signing key item's public key, the whole line (`ssh-ed25519 AAAA...`), from its "public key" field |
| `<email>` | Your GitHub account's verified e-mail address |
| `<admin>`, `<host>` | The host's admin user and name (`homeserver`) |
| `<login key>` | The host login key item's public key, the whole line (`ssh-ed25519 AAAA...`) |
| `<host key>` | A file name for that public key in `~/.ssh` (`homeserver-login`) |
| `<nas>`, `<nas user>` | The NAS's name and your user on it |

## 1. Turn on 1Password's SSH agent

- [ ] **1Password app**: Settings, Developer: turn on "Use the SSH agent".
- [ ] Check the agent lists your keys.
  ```
  # Mac
  SSH_AUTH_SOCK=~/Library/Group\ Containers/2BUA8C4S2C.com.1password/t/agent.sock ssh-add -l   # your keys, one per line
  ```

## 2. Sign commits with the SSH key

- [ ] Set git to sign every commit through 1Password, and to check SSH signatures against your own key.
  ```
  # Mac
  git config --global user.email '<email>'
  git config --global gpg.format ssh
  git config --global user.signingkey '<signing key>'
  git config --global gpg.ssh.program /Applications/1Password.app/Contents/MacOS/op-ssh-sign
  git config --global commit.gpgsign true
  mkdir -p ~/.config/git
  echo '<email> <signing key>' >> ~/.config/git/allowed_signers
  git config --global gpg.ssh.allowedSignersFile ~/.config/git/allowed_signers
  ```

- [ ] **GitHub**: Settings, SSH and GPG keys, New SSH key: Key type **Signing Key**, paste `<signing key>`.
- [ ] Check with a commit in a scratch repository (1Password asks to approve the signature).
  ```
  # Mac
  mkdir -p ~/sign-test && cd ~/sign-test && git init -q
  git commit --allow-empty -q -m 'signing test'
  git log --show-signature -1    # Good "git" signature for <email> with ED25519 key SHA256:...
  cd ~ && rm -r ~/sign-test
  ```

- [ ] **GitHub**: your next pull request's commits show **Verified**; a commit without it: the next steps.

## 3. Set up ssh

ssh takes the first value it finds for each setting, so every host that sets its own key or a password comes
**above** `Host *`, which points the rest at 1Password's agent.

- [ ] Save the host login key's public key where ssh can name it (a public key, not a secret).
  ```
  # Mac
  echo '<login key>' > ~/.ssh/<host key>.pub
  chmod 0644 ~/.ssh/<host key>.pub
  ```

- [ ] Edit `~/.ssh/config` to hold these blocks, in this order (keep your other blocks, each above `Host *`).
  ```
  # Mac: ~/.ssh/config
  Host <nas>
    User <nas user>
    PubkeyAuthentication no
    IdentityAgent none

  Host <host>
    User <admin>
    IdentitiesOnly yes
    IdentityFile ~/.ssh/<host key>.pub

  Host *
    IdentityAgent "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
  ```

- [ ] Check what ssh will use for each, then connect.
  ```
  # Mac
  ssh -G <host> | grep -iE '^(identityagent|identitiesonly|identityfile) '   # the agent, yes, ~/.ssh/<host key>.pub
  ssh -G <nas> | grep -iE '^(identityagent|pubkeyauthentication) '          # none, no
  ssh <host> true && echo ok                                                # ok
  ssh <nas> true && echo ok                                                 # asks for the password, then ok
  ```

## 4. If it fails

- [ ] `error: 1Password: invalid ssh public key` on a commit: `user.signingkey` is not a public key 1Password
  holds. Copy the item's "public key" field again, the whole line, and set it again; check it.
  ```
  # Mac
  git config --global user.signingkey '<signing key>'
  git config --global user.signingkey     # ssh-ed25519 AAAA..., the item's public key
  ```

- [ ] `Received disconnect ... Too many authentication failures`: the agent offered every key it holds before
  the right one, or before the password prompt. Give that host a block above `Host *` (step 3): one key with
  `IdentitiesOnly yes` and its `IdentityFile`, or `PubkeyAuthentication no` for a password login. For one
  command instead:
  ```
  # Mac
  ssh -o IdentitiesOnly=yes -i ~/.ssh/<host key>.pub <admin>@<host>   # one key
  ssh -o PubkeyAuthentication=no <nas user>@<nas>                      # the password
  ```

- [ ] `git log --show-signature` says `gpg.ssh.allowedSignersFile needs to be configured`: redo step 2's last
  two lines.

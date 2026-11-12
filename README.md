# ssh-helpers

Zsh functions for managing SSH keys and servers across cloud providers (Hetzner, DigitalOcean, AWS, …) on macOS. Pick a server from a fuzzy list to connect, create a key and its `~/.ssh/config` entry in one step, and recover cleanly when a provider reuses an IP address for a new server.

## Requirements

- macOS (uses `pbcopy` for the clipboard)
- zsh (the macOS default shell)
- [fzf](https://github.com/junegunn/fzf): `brew install fzf`

## Install

```sh
brew install fzf
git clone https://github.com/kessenma/ssh-helpers.git ~/ws/ssh-helpers
ln -s ~/ws/ssh-helpers/ssh-helpers.zsh ~/.ssh-helpers.zsh
```

Add this to `~/.zshrc`:

```sh
# SSH helpers (https://github.com/kessenma/ssh-helpers)
export SSH_HELPERS_KEY_COMMENT="you@example.com"   # optional: label for new keys (default: user@hostname)
[ -f ~/.ssh-helpers.zsh ] && source ~/.ssh-helpers.zsh
```

Then open a new terminal, or run `source ~/.zshrc`.

To update later: `git -C ~/ws/ssh-helpers pull`

## Commands

| Command | What it does |
|---|---|
| `ssh-manager` | Menu for everything below |
| `connect-ssh` | Pick a saved server with fzf and connect |
| `connect-new [ip]` | Connect to a server that isn't saved yet, optionally saving it |
| `new-ssh` | Create a key for a provider/app, add its config entry, and copy the public key to the clipboard |
| `add-ssh-ip <provider> <app> <ip>` | Add a config entry for a key you already have |
| `copy-ssh [keyname]` | Copy a public key to the clipboard |
| `list-servers` | List saved servers, plus keys that have no config entry yet |
| `remove-server` | Remove a server from `~/.ssh/config` (backed up to `config.bak`), and optionally delete its key |
| `fix-hostkey [alias-or-ip]` | Forget a server's stored host key (see below) |

Hosts for GitHub, GitLab and Bitbucket are left out of the server lists.

## Naming convention

Each server gets its own key, and the names are derived from a provider and an app name:

```
Key:   ~/.ssh/id_ed25519_<provider>_<app>    e.g. ~/.ssh/id_ed25519_hetzner_myapp
Host:  <provider>-<app>                      e.g. hetzner-myapp
```

So `ssh hetzner-myapp` works everywhere: in your terminal, scripts, `scp`, `rsync`, and VS Code Remote SSH.

## Recycled IPs and host keys

Providers like Hetzner often give a new server an IP address that a deleted server used before. SSH then refuses to connect with `REMOTE HOST IDENTIFICATION HAS CHANGED`, because it remembers the old server's host key.

- `connect-ssh` detects this and asks before removing the old key and reconnecting.
- `connect-new` clears an old key for the IP automatically, because you're telling it the server is new.
- `fix-hostkey` does the same thing manually.

Only accept the new key if you expected the server to change (you rebuilt it, or the IP is new to you). An unexpected host key change can mean someone is intercepting the connection.

## Setting up a new Mac

This repo only holds the functions. **Your keys and `~/.ssh/config` are not in it, and should never be committed anywhere.** To get access to your servers on a new Mac, pick one of these:

**Move your existing keys** (fastest). Use Migration Assistant, or copy `~/.ssh` over AirDrop or an encrypted drive. Then fix the permissions, because SSH refuses keys that other users can read:

```sh
chmod 700 ~/.ssh
chmod 600 ~/.ssh/config ~/.ssh/id_*
chmod 644 ~/.ssh/*.pub
```

**Or create fresh keys** (cleaner, since the old Mac's keys can be revoked). For each server, run `new-ssh`. Then add the new public key to the server's `~/.ssh/authorized_keys`, from a machine that still has access or through your provider's web console. Adding a key in the provider's dashboard usually only affects servers created afterwards.

Tip: give keys a passphrase, and add this to `~/.ssh/config` so macOS keeps the passphrase in the Keychain:

```
Host *
  UseKeychain yes
  AddKeysToAgent yes
```

## What this repo never contains

No keys, IP addresses, host names, or tokens. The functions read your local `~/.ssh` when they run, so everything about your servers stays on your machine.

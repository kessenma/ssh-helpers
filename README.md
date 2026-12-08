# ssh-helpers

Zsh functions for managing SSH keys and servers across cloud providers (Hetzner, DigitalOcean, AWS, …) on macOS. Pick a server from a fuzzy list to connect, create a key and its `~/.ssh/config` entry in one step, fix a server that stopped accepting your connection, and see what's running on all of your servers on one web page.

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
| `remove-server [alias]` | Remove a server from this Mac: its `~/.ssh/config` entry (backed up to `config.bak`), its stored host key, and optionally its key file (see below) |
| `repair-server [alias]` | Find out why a saved server won't connect, and fix it (see below) |
| `server-report [--no-open] [alias...]` | Check every saved server and open a page showing what runs where (see below) |
| `fix-hostkey [alias-or-ip]` | Forget a server's stored host key (see below) |

Hosts for GitHub, GitLab and Bitbucket are left out of the server lists.

## Server report

`server-report` connects to every server in `~/.ssh/config` at once and opens a page in your browser with:

- each server's CPUs, memory used and free, disk, load and uptime, so you can see where there's room before renting another server
- every Docker container with its memory and CPU use, grouped by project. Containers deployed with [Coolify](https://coolify.io) show their Coolify project and app names, and Coolify's own containers are grouped as "Coolify itself", so you can see what the platform costs on each server.
- services someone installed with systemd (unit files in `/etc/systemd/system`)
- servers it couldn't reach, with the reason

Each server is a card you can collapse; the page remembers which ones you collapsed. A web page opened from a file can't run commands on your Mac (no web page can), so the buttons copy the command to run instead: **Copy repair command** on an unreachable server, **Copy remove command** on every server, **Copy refresh command** at the top. **Open in Terminal** uses an `ssh://` link, which macOS opens in Terminal.

What it does on each server, read-only: reads `/proc` (or `sysctl` on a Mac), runs `df`, `docker ps` and `docker stats`, and lists systemd services. It connects with `BatchMode=yes`, so it never stops to ask for anything. A key with a passphrase has to be loaded in ssh-agent first (`repair-server` offers to do that). Docker needs root or the `docker` group; otherwise it tries `sudo -n`.

The page contains your servers' IPs, so it's saved outside this repo: `~/.cache/ssh-helpers/servers.html`, readable only by you. Set `SSH_HELPERS_REPORT_DIR` to save it somewhere else. `server-report hetzner-myapp` checks just the servers you name.

## Repairing a server

`repair-server` checks a saved server for these problems, in this order, and offers the fix for the first one it finds:

| Problem | Fix it offers |
|---|---|
| The key file is missing | Use another key you have, or make a new one |
| Other users can read the key file (ssh refuses it) | `chmod 600` |
| The server's host key changed | Forget the old host key (see the next section first) |
| The key has a passphrase that isn't loaded in ssh-agent | `ssh-add --apple-use-keychain`, which saves the passphrase in your Keychain |
| The server doesn't accept the key | Try another key you have, or make a new key and get a ready-to-paste command that installs it from the provider's web console |
| No answer | Enter the server's new IP, if it changed |

After each fix it tests the connection again. It asks before every change, tests a different key before saving it, and only edits `~/.ssh/config` once something works (the old file is kept as `~/.ssh/config.bak`).

For a server that was never saved (you only have its IP), use `connect-new <ip>` instead.

## Removing a server

`remove-server` is for a server you no longer use. It removes the server from this Mac only: its `~/.ssh/config` entry and its stored host key. The server itself keeps running, and most providers keep billing for it even when it's powered off, until you delete it in their dashboard.

It offers to delete the server's key file too, but not when another entry in `~/.ssh/config` uses the same key, and never for ssh's default keys (`~/.ssh/id_ed25519`, `id_rsa`, …), which ssh tries for any server without its own key. Deleting a shared key would lock you out of the other servers.

## Naming convention

Each server gets its own key, and the names are derived from a provider and an app name:

```
Key:   ~/.ssh/id_ed25519_<provider>_<app>    e.g. ~/.ssh/id_ed25519_hetzner_myapp
Host:  <provider>-<app>                      e.g. hetzner-myapp
```

So `ssh hetzner-myapp` works everywhere: in your terminal, scripts, `scp`, `rsync`, and VS Code Remote SSH.

## Recycled IPs and host keys

Providers like Hetzner often give a new server an IP address that a deleted server used before. SSH then refuses to connect with `REMOTE HOST IDENTIFICATION HAS CHANGED`, because it remembers the old server's host key.

- `connect-ssh` and `repair-server` detect this and ask before removing the old key.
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

# SSH Helper Functions
# https://github.com/kessenma/ssh-helpers
#
# Naming convention (multi-provider):
#   Key:  id_ed25519_<provider>_<app>   e.g. id_ed25519_hetzner_myapp
#   Host: <provider>-<app>              e.g. hetzner-myapp
#
# Optional: set SSH_HELPERS_KEY_COMMENT (e.g. your email) before sourcing
# this file to label new keys. Defaults to user@hostname.

# Main entry point — interactive SSH manager
ssh-manager() {
  echo "SSH Manager"
  echo "==========="
  echo "1) Connect to a server"
  echo "2) Connect to a new server (by IP)"
  echo "3) Create new SSH key"
  echo "4) Add IP to existing key"
  echo "5) Copy public key to clipboard"
  echo "6) List servers"
  echo "7) Remove a server"
  echo "8) Fix a changed host key (recycled IP)"
  echo ""
  echo -n "Choose [1-8]: "
  read choice

  case "$choice" in
    1) connect-ssh ;;
    2) connect-new ;;
    3) new-ssh ;;
    4) _add-ssh-ip-interactive ;;
    5) copy-ssh ;;
    6) list-servers ;;
    7) remove-server ;;
    8) fix-hostkey ;;
    *) echo "Invalid choice" ;;
  esac
}

# Slugify a name for host/key use: lowercase, only [a-z0-9-], no spaces
_slug() {
  print -r -- "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'
}

# Make sure ~/.ssh exists with the permissions ssh expects (fresh machines lack it)
_ensure-ssh-dir() {
  [[ -d ~/.ssh ]] || mkdir -m 700 ~/.ssh
}

# Append a Host block to ~/.ssh/config
# args: provider app ip user keypath
_write-ssh-config() {
  _ensure-ssh-dir
  printf "\nHost %s-%s\n  HostName %s\n  User %s\n  IdentityFile %s\n  IdentitiesOnly yes\n" \
    "$1" "$2" "$3" "$4" "$5" >> ~/.ssh/config
}

# Remove stored host key(s) for a target (alias or IP), including its resolved IP
_clear-hostkey() {
  local target="$1" ip
  ssh-keygen -R "$target" >/dev/null 2>&1
  ip=$(ssh -G "$target" 2>/dev/null | awk '/^hostname /{print $2; exit}')
  [[ -n "$ip" && "$ip" != "$target" ]] && ssh-keygen -R "$ip" >/dev/null 2>&1
}

# Connect; if it fails because the host key changed (recycled IP), offer to fix + retry
_ssh-connect() {
  local target="$1"
  ssh -o StrictHostKeyChecking=accept-new "$target"
  local rc=$?
  [[ $rc -eq 0 ]] && return 0

  # Was the failure specifically a changed host key?
  local probe
  probe=$(ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=yes "$target" true 2>&1)
  if echo "$probe" | grep -q "HOST IDENTIFICATION HAS CHANGED"; then
    echo ""
    echo "⚠️  Host key for '$target' has changed — usually a reassigned/recycled IP (common on Hetzner)."
    echo "    If you did NOT expect this, stop and investigate (possible man-in-the-middle)."
    echo -n "Remove the old host key and reconnect? [y/N]: "
    read fix
    if [[ "$fix" == [yY]* ]]; then
      _clear-hostkey "$target"
      echo "Old host key removed — reconnecting..."
      ssh -o StrictHostKeyChecking=accept-new "$target"
      return $?
    fi
    echo "Left known_hosts untouched."
  fi
  return $rc
}

# Manually clear a server's stored host key (menu option 8 / callable directly)
# Usage: fix-hostkey [alias-or-ip]
fix-hostkey() {
  local target="$1"
  if [[ -z "$target" ]]; then
    local hosts
    hosts=$(grep -E '^Host ' ~/.ssh/config 2>/dev/null | awk '{print $2}' | grep -vE '^\*$|github|gitlab|bitbucket')
    target=$(echo "$hosts" | fzf --prompt="Fix host key for which server? " --height=10)
  fi
  [[ -z "$target" ]] && { echo "Cancelled"; return 1; }
  _clear-hostkey "$target"
  echo "Cleared stored host key(s) for '$target' — next connect will trust the new key."
}

# Connect to a saved server via fzf picker (any provider)
connect-ssh() {
  local hosts
  # All Host entries except git hosts and wildcards
  hosts=$(grep -E '^Host ' ~/.ssh/config 2>/dev/null | awk '{print $2}' | grep -vE '^\*$|github|gitlab|bitbucket')

  if [[ -z "$hosts" ]]; then
    echo "No servers found in ~/.ssh/config"
    echo "Run 'new-ssh' to create one"
    return 1
  fi

  local selected
  selected=$(echo "$hosts" | fzf --prompt="Select server: " --height=10)

  if [[ -n "$selected" ]]; then
    echo "Connecting to $selected..."
    _ssh-connect "$selected"
  fi
}

# Connect to a brand-new server by IP (not yet in config)
# Usage: connect-new [ip]
connect-new() {
  setopt local_options null_glob

  local ip="$1"
  if [[ -z "$ip" ]]; then
    echo -n "Server IP: "
    read ip
  fi
  [[ -z "$ip" ]] && { echo "IP is required"; return 1; }

  echo -n "User (default: root): "
  read server_user
  server_user="${server_user:-root}"

  local key
  key=$(ls ~/.ssh/id_ed25519* 2>/dev/null | grep -vE '\.pub$|github|gitlab|bitbucket' \
    | fzf --prompt="Select SSH key: " --height=10)
  [[ -z "$key" ]] && { echo "No key selected"; return 1; }

  # A brand-new server may reuse an IP whose old host key is still cached — clear it
  if ssh-keygen -F "$ip" >/dev/null 2>&1; then
    echo "Found an old host key for $ip (recycled IP?) — clearing it."
    _clear-hostkey "$ip"
  fi

  echo -n "Save this server to your SSH config for next time? [y/N]: "
  read save
  if [[ "$save" == [yY]* ]]; then
    echo -n "Provider (e.g. hetzner) [hetzner]: "
    read provider
    provider="${provider:-hetzner}"
    provider="$(_slug "$provider")"
    echo -n "App name: "
    read app
    app="$(_slug "$app")"
    if [[ -n "$app" ]]; then
      local host="${provider}-${app}"
      _write-ssh-config "$provider" "$app" "$ip" "$server_user" "$key"
      echo "Saved as '${host}' — use 'connect-ssh' next time"
      echo "Connecting to ${host}..."
      ssh -o StrictHostKeyChecking=accept-new "$host"
      return
    else
      echo "No valid app name — connecting without saving."
    fi
  fi

  echo "Connecting to ${server_user}@${ip} with $(basename "$key")..."
  ssh -i "$key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new "${server_user}@${ip}"
}

# Create a new SSH key + optionally add config entry
new-ssh() {
  echo -n "Provider (e.g. hetzner, aws, digitalocean, vultr) [hetzner]: "
  read provider
  provider="${provider:-hetzner}"
  provider="$(_slug "$provider")"   # normalize: lowercase, no spaces

  echo -n "App name (e.g. myapp, staging): "
  read app_name
  app_name="$(_slug "$app_name")"
  if [[ -z "$app_name" ]]; then
    echo "App name is required (letters, numbers, dashes)"
    return 1
  fi

  echo -n "Server IP (leave blank if you don't have one yet): "
  read server_ip

  echo -n "User (default: root): "
  read server_user
  server_user="${server_user:-root}"

  local key_path="$HOME/.ssh/id_ed25519_${provider}_${app_name}"

  if [[ -f "$key_path" ]]; then
    echo "Key already exists: $key_path"
    return 1
  fi

  _ensure-ssh-dir
  ssh-keygen -t ed25519 -C "${SSH_HELPERS_KEY_COMMENT:-$USER@$(hostname -s)}" -f "$key_path"

  if [[ -n "$server_ip" ]]; then
    _write-ssh-config "$provider" "$app_name" "$server_ip" "$server_user" "$key_path"
    echo ""
    echo "SSH key created: $key_path"
    echo "SSH config added: ssh ${provider}-${app_name}"
  else
    echo ""
    echo "SSH key created: $key_path"
    echo "Run 'ssh-manager' option 4 to add the IP later"
  fi

  pbcopy < "${key_path}.pub"
  echo "Public key copied to clipboard — paste it on ${provider}"
}

# Add IP to an existing SSH key (called directly)
# Usage: add-ssh-ip <provider> <app_name> <ip>
add-ssh-ip() {
  if [[ -z "$1" || -z "$2" || -z "$3" ]]; then
    echo "Usage: add-ssh-ip <provider> <app_name> <ip>"
    return 1
  fi

  local provider="$(_slug "$1")"
  local app_name="$(_slug "$2")"
  local server_ip="$3"
  local key_path="$HOME/.ssh/id_ed25519_${provider}_${app_name}"

  if [[ ! -f "$key_path" ]]; then
    echo "No key found for: ${provider}-${app_name}"
    return 1
  fi

  echo -n "User (default: root): "
  read server_user
  server_user="${server_user:-root}"

  _write-ssh-config "$provider" "$app_name" "$server_ip" "$server_user" "$key_path"

  echo "SSH config added: ssh ${provider}-${app_name}"
}

# Interactive version — picks from keys missing a config entry
_add-ssh-ip-interactive() {
  setopt local_options null_glob
  local keys_without_config=()
  for key in ~/.ssh/id_ed25519_*_*.pub; do
    [[ ! -f "$key" ]] && continue
    local rest=$(basename "$key" .pub | sed 's/^id_ed25519_//')
    local provider="${rest%%_*}"
    local app="${rest#*_}"
    # skip git/service keys
    case "$provider" in github|gitlab|bitbucket) continue ;; esac
    if ! grep -q "^Host ${provider}-${app}$" ~/.ssh/config 2>/dev/null; then
      keys_without_config+=("${provider}:${app}")
    fi
  done

  if [[ ${#keys_without_config[@]} -eq 0 ]]; then
    echo "All SSH keys already have config entries"
    return 0
  fi

  local selected
  selected=$(printf '%s\n' "${keys_without_config[@]}" | fzf --prompt="Select key to configure (provider:app): " --height=10)

  if [[ -n "$selected" ]]; then
    local provider="${selected%%:*}"
    local app="${selected#*:}"
    echo -n "Server IP for ${provider}-${app}: "
    read server_ip
    if [[ -z "$server_ip" ]]; then
      echo "IP is required"
      return 1
    fi
    add-ssh-ip "$provider" "$app" "$server_ip"
  fi
}

# Copy SSH public key to clipboard
copy-ssh() {
  local key
  if [[ -n "$1" ]]; then
    key="$HOME/.ssh/$1.pub"
  else
    key=$(ls ~/.ssh/*.pub | fzf --prompt="Select SSH key: ")
  fi
  if [[ -f "$key" ]]; then
    pbcopy < "$key"
    echo "Copied $(basename "$key") to clipboard"
  else
    echo "Key not found: $key"
  fi
}

# List all servers from SSH config (any provider)
list-servers() {
  setopt local_options null_glob
  echo "Servers"
  echo "======="
  awk '
    /^Host / {
      host = $2
      is_git = (host ~ /github|gitlab|bitbucket/ || host ~ /\*/)
    }
    /HostName/ && !is_git { printf "  %-28s %s\n", host, $2 }
  ' ~/.ssh/config 2>/dev/null

  echo ""
  echo "Keys without config:"
  for key in ~/.ssh/id_ed25519_*_*.pub; do
    [[ ! -f "$key" ]] && continue
    local rest=$(basename "$key" .pub | sed 's/^id_ed25519_//')
    local provider="${rest%%_*}"
    local app="${rest#*_}"
    case "$provider" in github|gitlab|bitbucket) continue ;; esac
    if ! grep -q "^Host ${provider}-${app}$" ~/.ssh/config 2>/dev/null; then
      echo "  ${provider}-${app} (no IP yet)"
    fi
  done
}

# Remove a server: delete its Host block from config (and optionally its key)
remove-server() {
  local hosts host
  hosts=$(grep -E '^Host ' ~/.ssh/config 2>/dev/null | awk '{print $2}' | grep -vE '^\*$|github|gitlab|bitbucket')
  if [[ -z "$hosts" ]]; then
    echo "No servers found in ~/.ssh/config"
    return 1
  fi

  host=$(echo "$hosts" | fzf --prompt="Remove which server? " --height=10)
  [[ -z "$host" ]] && { echo "Cancelled"; return 1; }

  # Find the key this host uses (expand a leading ~)
  local key
  key=$(awk -v t="$host" '$1=="Host"{b=($2==t)} b && $1=="IdentityFile"{print $2; exit}' ~/.ssh/config)
  key="${key/#\~/$HOME}"

  echo ""
  echo "About to remove:"
  echo "  Host:  $host"
  [[ -n "$key" ]] && echo "  Key:   $key"
  echo ""
  echo -n "Remove '$host' from ~/.ssh/config? [y/N]: "
  read confirm
  if [[ "$confirm" != [yY]* ]]; then
    echo "Cancelled"
    return 1
  fi

  cp ~/.ssh/config ~/.ssh/config.bak
  awk -v t="$host" '$1=="Host"{skip=($2==t)} !skip' ~/.ssh/config > ~/.ssh/config.tmp \
    && mv ~/.ssh/config.tmp ~/.ssh/config
  echo "Removed '$host' from config (backup: ~/.ssh/config.bak)"

  if [[ -n "$key" && -f "$key" ]]; then
    echo -n "Also delete key files ${key} and ${key}.pub? [y/N]: "
    read delkey
    if [[ "$delkey" == [yY]* ]]; then
      rm -f "$key" "${key}.pub"
      echo "Deleted key files"
    else
      echo "Kept key files"
    fi
  fi
}

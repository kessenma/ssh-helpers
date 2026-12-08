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
  echo "8) Repair a server that won't connect"
  echo "9) Server report (what's running where, as a web page)"
  echo ""
  echo -n "Choose [1-9]: "
  read choice

  case "$choice" in
    1) connect-ssh ;;
    2) connect-new ;;
    3) new-ssh ;;
    4) _add-ssh-ip-interactive ;;
    5) copy-ssh ;;
    6) list-servers ;;
    7) remove-server ;;
    8) repair-server ;;
    9) server-report ;;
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
    hosts=$(_ssh-hosts)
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
  hosts=$(_ssh-hosts)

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

# Remove a server from this Mac: its Host block in ~/.ssh/config (backup: config.bak),
# its stored host key, and optionally its key file, but only when nothing else uses that key.
# The server itself is untouched; delete it in your provider's dashboard.
# Usage: remove-server [alias]
remove-server() {
  local host="$1" hosts key ip new
  local -a others same_ip
  if [[ -z "$host" ]]; then
    hosts=$(_ssh-hosts)
    [[ -z "$hosts" ]] && { echo "No servers found in ~/.ssh/config"; return 1; }
    host=$(print -r -- "$hosts" | fzf --prompt="Remove which server? " --height=10)
    [[ -z "$host" ]] && { echo "Cancelled"; return 1; }
  elif ! _ssh-hosts | grep -qxF -- "$host"; then
    echo "'$host' isn't in ~/.ssh/config"
    return 1
  fi

  key=$(_ssh-config-get "$host" IdentityFile); key="${key/#\~/$HOME}"
  ip=$(_ssh-config-get "$host" HostName)
  # Other entries using the same key file, or pointing at the same address
  others=(${(f)"$(_ssh-config-users IdentityFile "$key" "$host")"})
  same_ip=(${(f)"$(_ssh-config-users HostName "$ip" "$host")"})

  echo ""
  echo "About to remove from this Mac:"
  echo "  Host:  $host${ip:+ ($ip)}"
  [[ -n "$key" ]] && echo "  Key:   ${key/#$HOME/~}"
  echo ""
  echo "The server itself isn't touched. To stop paying for it, delete it in your provider's dashboard."
  _ask "Remove '$host' from ~/.ssh/config?" || { echo "Cancelled"; return 1; }

  new=$(awk -v t="$host" 'tolower($1) == "host" { skip = ($2 == t) } !skip' ~/.ssh/config) || return 1
  cp ~/.ssh/config ~/.ssh/config.bak || return 1
  print -r -- "$new" > ~/.ssh/config || return 1     # rewrite in place: keeps the file's mode
  echo "Removed '$host' from ~/.ssh/config (backup: ~/.ssh/config.bak)"

  # Forget its host key, unless another entry still points at the same address
  if [[ -n "$ip" ]] && (( ! ${#same_ip} )); then
    ssh-keygen -R "$ip" >/dev/null 2>&1
    ssh-keygen -R "$host" >/dev/null 2>&1
    echo "Forgot the stored host key for $ip"
  fi

  # Never offer to delete a key that something else still needs
  if [[ -n "$key" && -f "$key" ]]; then
    if (( ${#others} )); then
      echo "Kept ${key/#$HOME/~}: ${(j:, :)others} still $( (( ${#others} > 1 )) && echo use || echo uses ) it."
    elif [[ ${key:t} == id_(rsa|dsa|ecdsa|ecdsa_sk|ed25519|ed25519_sk) ]]; then
      echo "Kept ${key/#$HOME/~}: it's a default key, which ssh tries for any server without its own key."
    elif _ask "Also delete ${key/#$HOME/~} and its .pub? Nothing else in ~/.ssh/config uses it."; then
      rm -f "$key" "${key}.pub" && echo "Deleted the key files."
    else
      echo "Kept the key files."
    fi
  fi
}

# Host entries other than <except> whose <Key> is <value> (a leading ~ counts as $HOME)
# Usage: _ssh-config-users <Key> <value> <except>
_ssh-config-users() {
  [[ -z "$2" ]] && return 0
  awk -v k="${(L)1}" -v want="$2" -v except="$3" -v home="$HOME" '
    tolower($1) == "host" { h = $2 }
    tolower($1) == k { v = $2; sub(/^~/, home, v); if (v == want && h != except) print h }' ~/.ssh/config 2>/dev/null
}

# ---------------------------------------------------------------------------
# repair-server: find out why a saved server won't connect, and fix it
# ---------------------------------------------------------------------------

# Checks, in order, and offers the fix for the first problem it finds:
#   - the key file is missing, or other users can read it
#   - the server's host key changed (rebuilt server, reused IP)
#   - the key has a passphrase that isn't loaded in ssh-agent
#   - the server doesn't accept the key (switch to another key, or install a new one)
#   - no answer (server off, firewall, or its IP changed)
# Then tests again. ~/.ssh/config is only changed once a fix works (backup: config.bak).
# Usage: repair-server [alias]
repair-server() {
  local host="$1" ip key out perms new_ip
  local -i round=0
  [[ -z "$host" ]] && host=$(_ssh-hosts | fzf --prompt="Repair which server? " --height=10)
  [[ -z "$host" ]] && { echo "Cancelled"; return 1; }
  if ! _ssh-hosts | grep -qxF -- "$host"; then
    echo "'$host' isn't in ~/.ssh/config."
    echo "For a server you haven't saved yet, use: connect-new <ip>"
    return 1
  fi

  while (( round++ < 5 )); do
    ip=$(ssh -G "$host" 2>/dev/null | awk '/^hostname /{print $2; exit}')
    key=$(_ssh-config-get "$host" IdentityFile); key="${key/#\~/$HOME}"
    echo ""
    echo "Checking $host ($ip)"
    echo "  key: ${key:-none set, so ssh tries your default keys}"

    # Local key problems first: they make every test against the server fail
    if [[ -n "$key" && ! -f "$key" ]]; then
      echo "✗ That key file doesn't exist."
      _repair-auth "$host" "$key" missing && continue
      return 1
    fi
    if [[ -n "$key" ]]; then
      perms=$(stat -f '%Lp' "$key")
      if (( 8#$perms & 8#077 )); then
        echo "✗ Other users can read the key file (mode $perms), so ssh won't use it."
        _ask "Fix it with chmod 600?" && { chmod 600 "$key"; continue; }
        return 1
      fi
    fi

    out=$(ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new "$host" true 2>&1)
    if [[ $? -eq 0 ]]; then
      echo "✓ $host connects fine."
      return 0
    fi

    case "$out" in
      *"IDENTIFICATION HAS CHANGED"*)
        echo "✗ The server's host key has changed."
        echo "  Usually the server was rebuilt or its IP was reused (common on Hetzner)."
        echo "  If you did NOT expect this, stop and investigate: it can mean someone is intercepting the connection."
        _ask "Forget the old host key and trust the new one?" && { _clear-hostkey "$host"; continue; }
        return 1 ;;
      *"Permission denied"*)
        _repair-auth "$host" "$key" refused && continue
        return 1 ;;
      *"timed out"*|*"No route to host"*|*"Connection refused"*|*"resolve hostname"*)
        _last-line "$out"; echo "✗ No answer: $REPLY"
        echo "  The server may be off, its IP may have changed, or a firewall blocks SSH."
        echo "  Check the server's status and IP in your provider's dashboard."
        echo -n "New IP, if it changed (Enter to stop): "
        read new_ip
        [[ -z "$new_ip" ]] && return 1
        _ssh-config-set "$host" HostName "$new_ip" && continue
        return 1 ;;
      *)
        echo "✗ ssh failed:"
        print -r -- "$out" | tail -3 | sed 's/^/    /'
        echo "  For details, run: ssh -v $host"
        return 1 ;;
    esac
  done
  echo "Still not connecting after several fixes. For details, run: ssh -v $host"
  return 1
}

# The server refused the key, or the key file is missing.
# Offers: load the key's passphrase, switch to another key, or make and install a new one.
# Returns 0 when something changed and it's worth testing again.
_repair-auth() {
  local host="$1" key="$2" reason="$3" choice k fp user provider app newkey cmd

  # A key with a passphrase can't be used by non-interactive ssh until it's in the agent
  if [[ "$reason" == refused && -f "$key" ]] && ! ssh-keygen -y -P "" -f "$key" >/dev/null 2>&1; then
    fp=$(ssh-keygen -lf "${key}.pub" 2>/dev/null || ssh-keygen -lf "$key" 2>/dev/null)
    fp=${${(s: :)fp}[2]}
    if [[ -n "$fp" ]] && ! ssh-add -l 2>/dev/null | grep -qF -- "$fp"; then
      echo "✗ ${key:t} has a passphrase and isn't loaded in ssh-agent."
      echo "  Plain 'ssh $host' still works (it asks for the passphrase); scripts and tools can't."
      _ask "Load it now? (The passphrase is saved in your macOS Keychain)" && ssh-add --apple-use-keychain "$key" && return 0
      return 1
    fi
  fi

  [[ "$reason" == refused ]] && echo "✗ $host doesn't accept ${${key:t}:-any of your default keys}."
  echo ""
  echo "  1) Use another key I already have (tested before anything is saved)"
  echo "  2) Make a new key and add it to the server through the provider's web console"
  echo -n "Choose [1-2, Enter to stop]: "
  read choice

  case "$choice" in
    1)
      k=$(_ssh-private-keys | fzf --prompt="Key to try for $host: " --height=10)
      [[ -z "$k" ]] && return 1
      if _ssh-try-key "$host" "$k"; then
        echo "✓ ${k:t} works."
        _ssh-config-set "$host" IdentityFile "$k" && return 0
      else
        echo "✗ ${k:t} doesn't work either."
      fi
      return 1 ;;
    2)
      if [[ "$host" == *-* ]]; then provider=${host%%-*} app=${host#*-}; else provider=server app=$host; fi
      provider="$(_slug "$provider")" app="$(_slug "$app")"
      newkey="$HOME/.ssh/id_ed25519_${provider}_${app}"
      if [[ -f "$newkey" ]]; then
        echo "$newkey already exists. Choose option 1 and pick it instead."
        return 1
      fi
      _ensure-ssh-dir
      ssh-keygen -t ed25519 -C "${SSH_HELPERS_KEY_COMMENT:-$USER@$(hostname -s)}" -f "$newkey" || return 1
      user=$(ssh -G "$host" 2>/dev/null | awk '/^user /{print $2; exit}')
      cmd="mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '$(<"${newkey}.pub")' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
      print -rn -- "$cmd" | pbcopy
      echo ""
      echo "Created $newkey. Now the server needs its public key."
      echo "This command adds it, and it's on your clipboard:"
      echo ""
      echo "  $cmd"
      echo ""
      echo "Run it on the server, logged in as '$user'. Ways to get a shell there without SSH:"
      echo "  - The provider's web console (Hetzner: Cloud Console > server > Console;"
      echo "    DigitalOcean: Droplet > Access). No password? Both dashboards can reset the root password."
      echo "  - A tool that already manages the server, e.g. Coolify's Terminal page."
      echo "  - Another computer that can still SSH in."
      echo ""
      echo -n "Press Enter once it's added (or q to stop): "
      read choice
      [[ "$choice" == [qQ]* ]] && return 1
      if _ssh-try-key "$host" "$newkey"; then
        echo "✓ The new key works."
        _ssh-config-set "$host" IdentityFile "$newkey" && return 0
      fi
      echo "✗ The server still refuses the new key. Check the command ran as '$user'."
      echo "  Run repair-server $host again when it's in; it will offer the new key under option 1."
      return 1 ;;
  esac
  return 1
}

# Test one key against a saved server, ignoring the key its config names.
# Asks for the key's passphrase if it has one. Returns ssh's exit status.
_ssh-try-key() {
  local host="$1" key="$2" cfg
  cfg=$(ssh -G "$host" 2>/dev/null)
  ssh -F /dev/null -o IdentitiesOnly=yes -i "$key" -o ConnectTimeout=10 \
    -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no -o StrictHostKeyChecking=accept-new \
    -p "$(awk '/^port /{print $2; exit}' <<< "$cfg")" \
    "$(awk '/^user /{print $2; exit}' <<< "$cfg")@$(awk '/^hostname /{print $2; exit}' <<< "$cfg")" true
}

# Private keys in ~/.ssh (files that have a matching .pub), one per line
_ssh-private-keys() {
  setopt local_options null_glob
  local p
  for p in ~/.ssh/*.pub; do [[ -f "${p%.pub}" ]] && print -r -- "${p%.pub}"; done
}

# Print the value of <Key> in <host>'s block of ~/.ssh/config
# Usage: _ssh-config-get <host> <Key>
_ssh-config-get() {
  awk -v t="$1" -v k="${(L)2}" '
    tolower($1) == "host" { b = ($2 == t) }
    b && tolower($1) == k { print $2; exit }' ~/.ssh/config 2>/dev/null
}

# Set <Key> to <value> in <host>'s block of ~/.ssh/config, adding the line if missing.
# Keeps a backup in ~/.ssh/config.bak and rewrites the file in place (keeps its mode).
# Usage: _ssh-config-set <host> <Key> <value>
_ssh-config-set() {
  local host="$1" k="$2" v="$3" new
  [[ "$k" == IdentityFile ]] && v="${v/#$HOME/~}"
  # Blank lines are held back so a line added to a block lands before the gap after it
  new=$(awk -v t="$host" -v k="$k" -v v="$v" '
    function add() { if (b && !done) { print "  " k " " v; done = 1 } }
    /^[ \t]*$/ { held = held $0 "\n"; next }
    tolower($1) == "host" { add(); printf "%s", held; held = ""; b = ($2 == t); print; next }
    b && tolower($1) == tolower(k) { printf "%s", held; held = ""; if (!done) { print "  " k " " v; done = 1 }; next }
    { printf "%s", held; held = ""; print }
    END { add(); printf "%s", held }' ~/.ssh/config) || return 1
  cp ~/.ssh/config ~/.ssh/config.bak || return 1
  print -r -- "$new" > ~/.ssh/config || return 1
  echo "Updated ~/.ssh/config: $host $k $v (backup: ~/.ssh/config.bak)"
}

# Last non-empty line of $1, into $REPLY. ssh ends its errors with \r\n, so drop the \r.
# (An array is needed: ${${(f)x}[-1]} on one line gives its last character.)
_last-line() {
  local -a lines
  lines=("${(@f)${1//$'\r'/}}")
  lines=("${(@)lines:#}")
  REPLY=${lines[-1]}
}

# Ask a yes/no question; succeeds on y/Y
_ask() {
  local answer
  echo -n "$1 [y/N]: "
  read answer
  [[ "$answer" == [yY]* ]]
}

# ---------------------------------------------------------------------------
# server-report: one HTML page showing what runs on every saved server
# ---------------------------------------------------------------------------

# Snapshot every saved server (or only the aliases given) into an HTML page and open it.
# Read-only on the servers. The page has IPs in it, so it is written outside this repo.
# Usage: server-report [--no-open] [alias...]
server-report() {
  setopt local_options no_monitor no_notify
  local open_page=1
  [[ "$1" == --no-open ]] && { open_page=0; shift; }

  local -a hosts
  if (( $# )); then hosts=("$@"); else hosts=(${(f)"$(_ssh-hosts)"}); fi
  (( ${#hosts} )) || { echo "No servers found in ~/.ssh/config"; return 1; }

  local dir="${SSH_HELPERS_REPORT_DIR:-$HOME/.cache/ssh-helpers}"
  local out="$dir/servers.html" tmp h
  mkdir -p -m 700 "$dir" || return 1
  tmp=$(mktemp -d) || return 1

  echo "Checking ${#hosts} server(s): ${hosts[*]}"
  for h in "${hosts[@]}"; do
    # BatchMode: never prompt. A key with a passphrase must already be in ssh-agent.
    _report-probe | ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 \
      -o ServerAliveCountMax=3 -o StrictHostKeyChecking=accept-new "$h" 'sh -s' \
      >"$tmp/$h.out" 2>"$tmp/$h.err" &
  done
  wait

  ( umask 077; _report-html "$tmp" "${hosts[@]}" >"$out" )
  rm -rf "$tmp"
  echo "Report: $out"
  (( open_page )) && open "$out"
  return 0
}

# Saved server aliases, one per line (git hosts and wildcards left out)
_ssh-hosts() {
  grep -E '^Host ' ~/.ssh/config 2>/dev/null | awk '{print $2}' | grep -vE '^\*$|github|gitlab|bitbucket'
}

# The script server-report runs on each server with `sh -s`. POSIX sh, read-only.
# Prints one tab-separated record per line: <kind> <fields...>
_report-probe() {
  cat <<'PROBE'
T=$(printf '\t')
echo "hostname${T}$(hostname)"
echo "arch${T}$(uname -m)"
if [ "$(uname -s)" = Darwin ]; then
  echo "os${T}$(sw_vers -productName) $(sw_vers -productVersion)"
  echo "cpus${T}$(sysctl -n hw.ncpu)"
  boot=$(sysctl -n kern.boottime | sed 's/^{ sec = \([0-9]*\).*/\1/')
  echo "uptime${T}$(( $(date +%s) - boot ))"
  echo "load${T}$(sysctl -n vm.loadavg | awk '{print $2}')"
  vm_stat | awk -v t="$(( $(sysctl -n hw.memsize) / 1048576 ))" '
    /page size of/ {ps=$8} /^Pages free/ {f=$3} /^Pages inactive/ {i=$3} /^Pages speculative/ {s=$3}
    END {printf "mem\t%d\t%d\n", t, (f+i+s)*ps/1048576}'
  root=/System/Volumes/Data
else
  [ -r /etc/os-release ] && . /etc/os-release
  echo "os${T}${PRETTY_NAME:-$(uname -sr)}"
  echo "cpus${T}$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)"
  echo "uptime${T}$(awk '{print int($1)}' /proc/uptime)"
  echo "load${T}$(awk '{print $1}' /proc/loadavg)"
  awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} /^SwapTotal:/{st=$2} /^SwapFree:/{sf=$2}
    END {printf "mem\t%d\t%d\nswap\t%d\t%d\n", t/1024, a/1024, st/1024, (st-sf)/1024}' /proc/meminfo
  root=/
fi
df -kP "$root" | awk 'NR==2 {printf "disk\t%d\t%d\t%d\n", $2/1024, $3/1024, $4/1024}'

D=""
if command -v docker >/dev/null 2>&1; then
  if docker ps -q >/dev/null 2>&1; then D="docker"
  elif sudo -n docker ps -q >/dev/null 2>&1; then D="sudo -n docker"; fi
fi
if [ -n "$D" ]; then
  echo "docker${T}ok"
  # Join memory/CPU from `docker stats` onto `docker ps` by container name
  {
    $D stats --no-stream --format 'S{{.Name}}\t{{.MemUsage}}\t{{.CPUPerc}}' 2>/dev/null
    $D ps -a --format 'P{{.Names}}\t{{.Image}}\t{{.State}}\t{{.Status}}\t{{.Label "coolify.projectName"}}\t{{.Label "coolify.resourceName"}}\t{{.Label "com.docker.compose.project"}}' 2>/dev/null
  } | awk -F'\t' -v OFS='\t' '
    function mb(s,  n, u) { n = s + 0; u = s; sub(/^[0-9.]+/, "", u)
      if (u ~ /^G/) return n * 1024; if (u ~ /^M/) return n; if (u ~ /^[kK]/) return n / 1024; return n / 1048576 }
    /^S/ { n = substr($1, 2); split($2, m, " / "); mem[n] = mb(m[1]); cpu[n] = $3; next }
    /^P/ { n = substr($1, 2)
      print "ctr", n, $2, $3, $4, (n in mem ? sprintf("%.0f", mem[n]) : ""), cpu[n], $5, $6, $7 }'
fi

# Services someone installed (unit file in /etc/systemd/system), not distro defaults
if command -v systemctl >/dev/null 2>&1; then
  systemctl list-units --type=service --state=running --no-legend --plain 2>/dev/null | awk '{print $1}' |
  while read -r u; do
    case "$(systemctl show -p FragmentPath --value "$u" 2>/dev/null)" in
      /etc/systemd/system/*) echo "svc${T}${u}${T}$(systemctl show -p Description --value "$u" 2>/dev/null)" ;;
    esac
  done
fi
exit 0
PROBE
}

# HTML-escape $1 into $REPLY
_report-esc() {
  REPLY=${1//&/&amp;}; REPLY=${REPLY//</&lt;}; REPLY=${REPLY//>/&gt;}; REPLY=${REPLY//\"/&quot;}
}

# Megabytes -> "512 MB" or "3.7 GB", into $REPLY
_report-size() {
  if (( $1 >= 1024 )); then printf -v REPLY '%.1f GB' $(( $1 / 1024.0 )); else REPLY="$1 MB"; fi
}

# Percentage -> ok / warn / crit, into $REPLY
_report-level() {
  REPLY=ok
  (( $1 >= 90 )) && REPLY=crit || { (( $1 >= 75 )) && REPLY=warn; }
}

# Percentage -> a small bar, into $REPLY
_report-meter() {
  _report-level $1
  REPLY="<div class=\"meter\"><span class=\"$REPLY\" style=\"width:$1%\"></span></div>"
}

# Build the page from the probe output in $1 for the aliases that follow.
# The page can't run commands (no browser page can), so its buttons copy the
# ssh-helpers command to run, and "Open in Terminal" uses an ssh:// link.
_report-html() {
  local LC_ALL=C
  local tmp=$1; shift
  # Declared once up here: in zsh, `local x` on an already-set x prints it
  local h line g key alias host_ip ip err errline hint state dot app sub img groups
  local body chips svc_html mem_cell disk_cell machine machine_cell name_cell ctr_cell badges level section
  local -i used pct cores mem_total=0 mem_free=0 n_up=0 n_run=0 n_stop=0 total_run=0
  local -a f rows sections ctrs sorted svcs down match mbegin mend
  local -A info grp_of gmem gcount
  local remove_tip="it takes the server out of ~/.ssh/config on this Mac. The server itself keeps running (and billing) until you delete it in your provider's dashboard."

  for h in "$@"; do
    _report-esc "$h"; alias=$REPLY
    ip=$(ssh -G "$h" 2>/dev/null | awk '/^hostname /{print $2; exit}')
    _report-esc "$ip"; host_ip=$REPLY

    # Unreachable: summary row plus an always-open card with the repair command
    if ! grep -q '^hostname' "$tmp/$h.out" 2>/dev/null; then
      err=$(<"$tmp/$h.err")
      case $err in
        *"IDENTIFICATION HAS CHANGED"*) hint="The server's host key changed. That's expected if it was rebuilt or its IP was reused; otherwise investigate before trusting it." ;;
        *"Permission denied"*) hint="The server refused the key. If the key has a passphrase, it has to be loaded in ssh-agent first." ;;
        *"timed out"*|*"No route"*|*"refused"*) hint="No answer. The server may be off, its IP may have changed, or a firewall blocks SSH." ;;
        *"resolve"*) hint="The host name doesn't resolve." ;;
        *) hint="" ;;
      esac
      _last-line "$err"; _report-esc "${REPLY:-no output}"; errline=$REPLY
      down+=("$alias")
      rows+=("<tr><td><a href=\"#h-$alias\"><b>$alias</b></a><div class=\"sub\">$host_ip</div></td><td colspan=\"6\"><span class=\"down\">Unreachable:</span> $errline<div class=\"sub\">$hint</div></td></tr>")
      sections+=("<details class=\"card server is-down\" id=\"h-$alias\" open>
<summary><span class=\"title\"><b>$alias</b><span class=\"sub\">$host_ip</span></span><span class=\"badges\"><span class=\"badge crit\">unreachable</span></span></summary>
<div class=\"panel\"><p class=\"down\">$errline</p>${hint:+<p class=\"sub\">$hint</p>}
<div class=\"actions\"><button class=\"primary\" data-copy=\"repair-server $alias\">Copy repair command</button>
<button class=\"danger push\" data-copy=\"remove-server $alias\" title=\"$remove_tip\">Copy remove command</button></div>
<p class=\"sub\">Paste a command in your terminal; both ask before changing anything. <b>Repair</b> finds out why it won't connect. <b>Remove</b> is for a server you no longer use: $remove_tip</p></div></details>")
      continue
    fi

    info=() ctrs=() svcs=() grp_of=() gmem=() gcount=()
    while IFS= read -r line; do
      f=("${(@ps:\t:)line}")
      case $f[1] in
        ctr)  ctrs+=("$line"); [[ -n $f[8] ]] && grp_of[$f[2]]=$f[8] ;;
        svc)  svcs+=("$line") ;;
        mem)  info[mem_total]=$f[2] info[mem_avail]=$f[3] ;;
        swap) info[swap_total]=$f[2] info[swap_used]=$f[3] ;;
        disk) info[disk_size]=$f[2] info[disk_used]=$f[3] info[disk_avail]=$f[4] ;;
        *)    info[$f[1]]=$f[2] ;;
      esac
    done < "$tmp/$h.out"
    (( n_up++ ))
    (( mem_total += info[mem_total], mem_free += info[mem_avail] ))

    # Containers: group by Coolify project (or compose project); running first, biggest first
    sorted=() n_run=0 n_stop=0
    for line in "${ctrs[@]}"; do
      f=("${(@ps:\t:)line}")
      if [[ -n $f[8] ]]; then g=$f[8]
      elif [[ $f[2] == *-proxy && -n ${grp_of[${f[2]%-proxy}]} ]]; then g=${grp_of[${f[2]%-proxy}]}
      elif [[ $f[2] == coolify* ]]; then g="Coolify itself"
      elif [[ -n $f[10] ]]; then g=$f[10]
      else g="(no project)"; fi
      if [[ $f[4] == running ]]; then
        (( n_run++, gcount[$g]++, gmem[$g] += ${f[6]:-0} ))
        key=0
      else
        (( n_stop++ )); key=1
      fi
      printf -v key '%s%07d' $key $(( 9999999 - ${f[6]:-0} ))
      sorted+=("$key"$'\t'"$g"$'\t'"$line")
    done
    (( total_run += n_run ))

    body="" chips=""
    for line in "${(o)sorted[@]}"; do
      f=("${(@ps:\t:)line}")
      g=$f[2]; f=("${(@)f[3,-1]}")     # drop the sort key and group; now f is the ctr record
      case $f[4] in
        running) [[ $f[5] == *unhealthy* ]] && dot=bad || dot=ok ;;
        restarting|dead) dot=bad ;;
        *) dot=idle ;;
      esac
      img=$f[3]
      [[ $img =~ ':([0-9a-f]{7})[0-9a-f]{33}$' ]] && img="${img%:*}:${match[1]}"
      if [[ -n $f[9] ]]; then app=$f[9] sub=$f[2]; else app=$f[2] sub=""; fi
      _report-esc "$app"; app=$REPLY
      _report-esc "$sub"; sub=$REPLY
      _report-esc "$img"; img=$REPLY
      _report-esc "$g"; g=$REPLY
      _report-esc "$f[5]"; state=$REPLY
      if [[ -n $f[6] ]]; then _report-size "$f[6]"; else REPLY=""; fi
      [[ $dot == idle ]] && body+="<tr class=\"stopped\">" || body+="<tr>"
      body+="<td><b>$app</b>${sub:+<div class=\"sub\">$sub</div>}</td><td class=\"nowrap\">$g</td><td><span class=\"dot $dot\"></span>$state</td><td class=\"num\">$REPLY</td><td class=\"num\">${f[7]}</td><td class=\"img\">$img</td></tr>"
    done
    for g in ${(k)gmem}; do
      printf -v key '%07d' $(( 9999999 - gmem[$g] ))
      groups+="$key"$'\t'"$g"$'\n'
    done
    for line in ${(o)${(f)groups}}; do
      g=${line#*$'\t'}
      _report-size "${gmem[$g]}"; sub=$REPLY
      _report-esc "$g"
      chips+="<span class=\"chip\">$REPLY &middot; ${gcount[$g]} running &middot; $sub</span>"
    done
    groups=""

    svc_html=""
    for line in "${svcs[@]}"; do
      f=("${(@ps:\t:)line}")
      _report-esc "$f[2]"; app=$REPLY; _report-esc "$f[3]"
      svc_html+="<tr><td><b>$app</b></td><td>$REPLY</td></tr>"
    done

    # Summary row, and the badges shown on the collapsed card
    cores=${info[cpus]:-1}
    used=$(( info[mem_total] - info[mem_avail] ))
    pct=$(( info[mem_total] ? used * 100 / info[mem_total] : 0 ))
    _report-meter $pct; mem_cell=$REPLY
    _report-level $pct; level=$REPLY
    _report-size "${info[mem_avail]}"; badges="<span class=\"badge $level\">$REPLY RAM free</span>"
    _report-size $used; mem_cell+="$REPLY used"; _report-size "${info[mem_avail]}"; mem_cell+=" &middot; <b>$REPLY free</b>"
    (( info[swap_used] > 0 )) && { _report-size "${info[swap_used]}"; mem_cell+="<div class=\"sub\">swap in use: $REPLY</div>"; }
    pct=$(( info[disk_used] + info[disk_avail] ? info[disk_used] * 100 / (info[disk_used] + info[disk_avail]) : 0 ))
    _report-meter $pct; disk_cell=$REPLY
    _report-level $pct; badges+="<span class=\"badge $REPLY\">disk $pct%</span>"
    _report-size "${info[disk_used]}"; disk_cell+="$REPLY of "; _report-size "${info[disk_size]}"; disk_cell+=$REPLY
    _report-size "${info[mem_total]}"; machine="$cores vCPU &middot; $REPLY RAM &middot; ${info[arch]}"
    _report-esc "${info[os]}"; machine_cell="$machine<div class=\"sub\">$REPLY</div>"; machine+=" &middot; $REPLY"
    _report-esc "${info[hostname]}"; name_cell="<a href=\"#h-$alias\"><b>$alias</b></a><div class=\"sub\">$REPLY &middot; $host_ip</div>"
    if [[ -z ${info[docker]} ]]; then ctr_cell="<span class=\"sub\">no Docker access</span>"
    else
      ctr_cell="$n_run running"
      (( n_stop )) && ctr_cell+="<div class=\"sub\">$n_stop stopped</div>"
      badges+="<span class=\"badge\">$n_run running</span>"
    fi
    _report-esc "${info[load]}"
    rows+=("<tr><td>$name_cell</td><td>$machine_cell</td><td>$mem_cell</td><td>$disk_cell</td><td class=\"num\">$REPLY <span class=\"sub\">/ $cores</span></td><td>$ctr_cell</td><td class=\"num\">$(( info[uptime] / 86400 )) d</td></tr>")

    # The server's card: collapsible, with actions, project chips and containers
    section="<details class=\"card server\" id=\"h-$alias\" open>
<summary><span class=\"title\"><b>$alias</b><span class=\"sub\">$machine</span></span><span class=\"badges\">$badges</span></summary>
<div class=\"panel\"><div class=\"actions\"><a class=\"btn\" href=\"ssh://$alias\">Open in Terminal</a><button data-copy=\"ssh $alias\">Copy ssh command</button>
<button class=\"danger push\" data-copy=\"remove-server $alias\" title=\"$remove_tip\">Copy remove command</button></div>"
    [[ -n $chips ]] && section+="<div class=\"chips\">$chips</div>"
    if [[ -n $body ]]; then
      section+="<table><thead><tr><th>App</th><th>Project</th><th>Status</th><th class=\"num\">Memory</th><th class=\"num\">CPU</th><th>Image</th></tr></thead><tbody>$body</tbody></table>"
    elif [[ -n ${info[docker]} ]]; then
      section+="<p class=\"sub\">No containers.</p>"
    else
      section+="<p class=\"sub\">Docker isn't installed, or this SSH user can't reach it.</p>"
    fi
    [[ -n $svc_html ]] && section+="<h3>Installed services</h3><table><tbody>$svc_html</tbody></table>"
    sections+=("$section</div></details>")
  done

  _report-size $mem_free; local t_free=$REPLY
  _report-size $mem_total; local t_total=$REPLY
  local stamp=$(date '+%Y-%m-%d %H:%M %Z') epoch=$(date +%s)
  local down_note=""
  (( ${#down} )) && down_note="<div class=\"stat\"><span class=\"sub\">Unreachable</span><b class=\"down\">${#down}</b><span class=\"sub\">${(j:, :)down}</span></div>"

  cat <<HTML
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Servers &middot; $stamp</title>
<style>
:root { color-scheme: light dark; --bg:#f6f7f9; --card:#fff; --fg:#1d2330; --muted:#6b7280; --line:#e5e7eb;
  --ok:#16a34a; --warn:#d97706; --crit:#dc2626; --track:#e5e7eb; --chip:#eef2ff; --chipfg:#3730a3; }
@media (prefers-color-scheme: dark) { :root { --bg:#0f1115; --card:#171a21; --fg:#e6e8ee; --muted:#9aa3b2;
  --line:#272b35; --track:#2a2f3a; --chip:#1e2440; --chipfg:#c7d2fe; } }
* { box-sizing: border-box; }
body { margin:0; padding:32px 24px; background:var(--bg); color:var(--fg);
  font:14px/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
main { max-width:1280px; margin:0 auto; }
h1 { font-size:22px; margin:0 0 2px; } h3 { font-size:14px; margin:18px 0 6px; }
a { color:inherit; text-decoration:none; } a:hover b { text-decoration:underline; }
p { margin:0 0 8px; }
.sub { color:var(--muted); font-size:12px; font-weight:normal; }
header.top { display:flex; justify-content:space-between; align-items:flex-end; gap:16px; flex-wrap:wrap; }
.stale { color:var(--warn); font-weight:600; }
.totals { display:flex; gap:12px; flex-wrap:wrap; margin:20px 0; }
.stat { background:var(--card); border:1px solid var(--line); border-radius:10px; padding:12px 16px; min-width:170px; }
.stat b { display:block; font-size:22px; margin:2px 0; }
.card { background:var(--card); border:1px solid var(--line); border-radius:12px; padding:16px 20px; margin:16px 0; overflow-x:auto; }
.card.is-down { border-color:color-mix(in srgb, var(--crit) 45%, var(--line)); }
details.server > summary { list-style:none; cursor:pointer; display:flex; justify-content:space-between;
  align-items:center; gap:8px 16px; flex-wrap:wrap; user-select:none; }
details.server > summary::-webkit-details-marker { display:none; }
.title { display:flex; align-items:baseline; gap:4px 12px; flex-wrap:wrap; }
.title b { font-size:17px; }
.title::before { content:""; align-self:center; width:7px; height:7px; margin:0 4px 0 2px;
  border-right:2px solid var(--muted); border-bottom:2px solid var(--muted); transform:rotate(-45deg); transition:transform .15s; }
details[open] > summary .title::before { transform:rotate(45deg); }
.panel { margin-top:14px; }
.badges { display:flex; gap:6px; flex-wrap:wrap; }
.badge { font-size:12px; padding:2px 9px; border-radius:999px; background:var(--track); white-space:nowrap; }
.badge.warn { background:color-mix(in srgb, var(--warn) 18%, transparent); color:var(--warn); }
.badge.crit { background:color-mix(in srgb, var(--crit) 16%, transparent); color:var(--crit); }
.actions { display:flex; gap:8px; align-items:center; flex-wrap:wrap; margin:0 0 12px; }
button, .btn { font:inherit; font-size:13px; padding:5px 12px; border-radius:7px; border:1px solid var(--line);
  background:var(--card); color:var(--fg); cursor:pointer; }
button:hover, .btn:hover { border-color:var(--muted); }
button.primary { background:var(--fg); color:var(--bg); border-color:var(--fg); }
button.danger { color:var(--crit); border-color:color-mix(in srgb, var(--crit) 35%, var(--line)); }
button.danger:hover { border-color:var(--crit); }
.actions .push { margin-left:auto; }
table { width:100%; border-collapse:collapse; }
th { text-align:left; font-weight:600; color:var(--muted); font-size:12px; padding:6px 10px; border-bottom:1px solid var(--line); white-space:nowrap; }
td { padding:8px 10px; border-bottom:1px solid var(--line); vertical-align:top; }
tbody tr:last-child td { border-bottom:0; }
.num { text-align:right; font-variant-numeric:tabular-nums; white-space:nowrap; }
.nowrap { white-space:nowrap; }
.meter { height:8px; border-radius:4px; background:var(--track); overflow:hidden; width:150px; margin:4px 0; }
.meter span { display:block; height:100%; background:var(--ok); }
.meter .warn { background:var(--warn); } .meter .crit { background:var(--crit); }
.dot { display:inline-block; width:8px; height:8px; border-radius:50%; margin-right:6px; background:var(--ok); }
.dot.bad { background:var(--crit); } .dot.idle { background:var(--muted); }
tr.stopped td { opacity:.55; }
.chips { display:flex; flex-wrap:wrap; gap:6px; margin:0 0 10px; }
.chip { background:var(--chip); color:var(--chipfg); border-radius:999px; padding:3px 10px; font-size:12px; }
.down { color:var(--crit); }
.img { font-family:ui-monospace, Menlo, monospace; font-size:12px; color:var(--muted); word-break:break-all; }
#toast { position:fixed; left:50%; bottom:24px; transform:translate(-50%, 16px); opacity:0; transition:.2s;
  background:var(--fg); color:var(--bg); padding:10px 16px; border-radius:8px; font-size:13px; pointer-events:none; max-width:90vw; }
#toast.show { opacity:1; transform:translate(-50%, 0); }
</style></head><body><main>
<header class="top">
  <div><h1>Servers</h1>
  <div class="sub">From ~/.ssh/config &middot; <span id="age" data-t="$epoch" title="$stamp">taken $stamp</span> &middot; "free" memory is what the OS reports as available</div></div>
  <div class="actions" style="margin:0">
    <button data-copy="server-report">Copy refresh command</button>
    <button id="expand">Expand all</button><button id="collapse">Collapse all</button>
  </div>
</header>
<div class="totals">
  <div class="stat"><span class="sub">Reachable</span><b>$n_up of $#</b><span class="sub">servers</span></div>
  <div class="stat"><span class="sub">Free memory</span><b>$t_free</b><span class="sub">of $t_total on reachable servers</span></div>
  <div class="stat"><span class="sub">Containers running</span><b>$total_run</b><span class="sub">across all servers</span></div>
  $down_note
</div>
<section class="card"><table>
<thead><tr><th>Server</th><th>Machine</th><th>Memory</th><th>Disk</th><th class="num">Load (1m)</th><th>Containers</th><th class="num">Up</th></tr></thead>
<tbody>
${(F)rows}
</tbody></table></section>
${(F)sections}
</main>
<div id="toast" role="status" aria-live="polite"></div>
<script>
(() => {
  const toast = document.getElementById('toast');
  let timer;
  const say = (msg) => {
    toast.textContent = msg; toast.classList.add('show');
    clearTimeout(timer); timer = setTimeout(() => toast.classList.remove('show'), 3000);
  };
  const copy = (text) => {
    const done = () => say('Copied: ' + text + '  (paste it in your terminal)');
    const fallback = () => {
      const t = document.createElement('textarea');
      t.value = text; t.style.position = 'fixed'; t.style.opacity = '0';
      document.body.appendChild(t); t.select();
      try { document.execCommand('copy') ? done() : say('Copy failed. The command is: ' + text); }
      catch (e) { say('Copy failed. The command is: ' + text); }
      t.remove();
    };
    if (navigator.clipboard && window.isSecureContext) navigator.clipboard.writeText(text).then(done, fallback);
    else fallback();
  };

  const servers = [...document.querySelectorAll('details.server')];
  const byHash = (hash) => document.getElementById(decodeURIComponent(hash.slice(1)));

  document.addEventListener('click', (e) => {
    const b = e.target.closest('[data-copy]');
    if (b) { e.preventDefault(); copy(b.dataset.copy); return; }
    const a = e.target.closest('a[href^="#h-"]');      // summary table link: open that server's card
    if (a) { const d = byHash(a.hash); if (d) d.open = true; }
  });

  // Remember which cards were collapsed. Unreachable servers always start open.
  const KEY = 'ssh-helpers.collapsed';
  let collapsed = [];
  try { collapsed = JSON.parse(localStorage.getItem(KEY) || '[]'); } catch (e) {}
  const save = () => { try { localStorage.setItem(KEY, JSON.stringify(collapsed)); } catch (e) {} };
  servers.forEach((d) => {
    if (!d.classList.contains('is-down') && collapsed.includes(d.id)) d.open = false;
    d.addEventListener('toggle', () => {
      collapsed = collapsed.filter((id) => id !== d.id);
      if (!d.open) collapsed.push(d.id);
      save();
    });
  });
  document.getElementById('expand').onclick = () => servers.forEach((d) => { d.open = true; });
  document.getElementById('collapse').onclick = () => servers.forEach((d) => { d.open = false; });
  if (location.hash) { const d = byHash(location.hash); if (d) d.open = true; }

  // "taken 5 min ago", flagged once the snapshot is more than 6 hours old
  const age = document.getElementById('age');
  const mins = Math.round((Date.now() / 1000 - Number(age.dataset.t)) / 60);
  age.textContent = 'taken ' + (mins < 1 ? 'just now' : mins < 60 ? mins + ' min ago'
    : mins < 1440 ? Math.round(mins / 60) + ' h ago' : Math.round(mins / 1440) + ' days ago');
  if (mins > 360) { age.classList.add('stale'); age.textContent += '. Refresh with: server-report'; }
})();
</script>
</body></html>
HTML
}

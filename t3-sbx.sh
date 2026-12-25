#!/usr/bin/env bash
# t3-sbx.sh — create a Docker Sandbox for the current folder, ready for T3 Code over SSH.
#
# Usage (run from your project folder):
#   curl -fsSL https://raw.githubusercontent.com/lepreem/t3-sbx/main/t3-sbx.sh | bash                    # name from folder
#   curl -fsSL https://raw.githubusercontent.com/lepreem/t3-sbx/main/t3-sbx.sh | bash -s -- my-sandbox  # custom name
#
# Optional env vars:
#   AGENT=claude   agent template to base the sandbox on (default: claude)
#   KIT=...        force a specific T3 kit instead of trying the known names
#   HEAVY=1        set up the shared queue for heavy commands without asking (0 = skip it)

# The braces make bash read the whole script before running it. Otherwise, when
# piped via curl | bash, the first ssh call swallows the rest of the script.
{
set -euo pipefail

AGENT="${AGENT:-claude}"
PROJECT_DIR="$(pwd)"

# Lowercase both custom and folder-derived names, preserving the actual mount path.
NAME="${1:-}"
if [[ -z "$NAME" ]]; then
  NAME="$(basename "$PROJECT_DIR" | LC_ALL=C sed -E 's/[^a-zA-Z0-9-]+/-/g; s/^-+//; s/-+$//')"
  NAME="${NAME:-t3sbx}"
fi
NAME="$(printf '%s' "$NAME" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
HOST="${NAME}.sbx"

# The kit has been published under several names; try them in order.
if [[ -n "${KIT:-}" ]]; then
  KITS=("$KIT")
else
  KITS=(
    "docker.io/sbx/t3code-kit:latest"
    "docker.io/sbx/t3code:latest"
    "docker.io/docker/sbx-kit-t3code:latest"
  )
fi

say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!!  %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mxx  %s\033[0m\n' "$*" >&2; exit 1; }

# --- 1. Prerequisites --------------------------------------------------------
say "Checking prerequisites"
command -v sbx >/dev/null 2>&1 || die "sbx not found. Install it first:
    macOS:   brew install docker/tap/sbx
    Windows: winget install Docker.sbx
  then run: sbx login"
command -v ssh >/dev/null 2>&1 || die "ssh client not found."
echo "sbx: $(sbx version 2>/dev/null | head -n1 || echo 'unknown version') (needs 0.37.0+)"
echo "Project folder: $PROJECT_DIR"
echo "Sandbox name:   $NAME  (SSH host: $HOST)"

# --- 1b. Docker sign-in ------------------------------------------------------
# The sign-in expires every so often, and then every sbx command fails with
# "not signed in to Docker". Sign in here instead of failing further down.
say "Checking Docker sign-in"
if LS_OUT="$(sbx ls --quiet 2>&1)"; then
  echo "Signed in."
elif grep -qiE 'not signed in|sbx login' <<<"$LS_OUT"; then
  warn "Not signed in to Docker. Running 'sbx login' — finish signing in in your browser."
  # Use the terminal for input, so this also works when piped via curl | bash.
  if { exec 3</dev/tty; } 2>/dev/null; then
    sbx login <&3 || die "sbx login failed. Run 'sbx login' yourself, then rerun this script."
    exec 3<&-
  else
    sbx login </dev/null || die "sbx login failed. Run 'sbx login' yourself, then rerun this script."
  fi
  sbx ls --quiet >/dev/null || die "Still can't list sandboxes after signing in. Check 'sbx ls'."
else
  die "Couldn't list sandboxes:
$LS_OUT"
fi

# --- 2. Network policy: allow-all --------------------------------------------
# The sandbox itself (a VM that only sees the project folder) is what protects
# the host; the network policy only gates outbound traffic. allow-all means
# agents never stall on firewall approval prompts.
# sbx refuses to start anything until the global policy is initialized, so do
# that first if needed. An existing non-allow-all global policy is left alone;
# step 3b opens up just this sandbox instead.
say "Checking the global network policy"
POLICY_LS="$(sbx policy ls 2>&1 || true)"
if grep -q 'not been initialized' <<<"$POLICY_LS"; then
  sbx policy init allow-all || die "Couldn't initialize the global policy to allow-all."
else
  echo "Already initialized."
fi

# --- 3. Create the sandbox ---------------------------------------------------
sandbox_exists() {
  local names match
  names="$(sbx ls --quiet)" || die "Couldn't list sandboxes. Check 'sbx ls' and the error above."
  if grep -Fxq -- "$NAME" <<<"$names"; then
    return 0
  fi

  # Older versions passed custom names through unchanged. Use the stored spelling
  # for sbx commands when there's a single match, keeping the SSH host lowercase.
  match="$(LC_ALL=C grep -Fxi -- "$NAME" <<<"$names")" || return 1
  [[ "$match" != *$'\n'* ]] || die "Multiple sandboxes match '$NAME' ignoring case. Check 'sbx ls'."
  NAME="$match"
}

if sandbox_exists; then
  warn "A sandbox named '$NAME' already exists — reusing it."
else
  # Confirm first, so running this from the wrong folder doesn't silently make a new sandbox.
  # Read from the terminal directly so this also works when piped via curl | bash.
  warn "No sandbox named '$NAME' exists yet."
  { exec 3</dev/tty; } 2>/dev/null || die "No terminal to ask on. Run this from an interactive shell."
  read -r -u 3 -p "Create a new one for $PROJECT_DIR? [y/N] " REPLY || REPLY=""
  exec 3<&-
  [[ "$REPLY" =~ ^[Yy]([Ee][Ss])?$ ]] || die "Not creating a sandbox. Run 'sbx ls' to see existing ones."

  say "Creating sandbox '$NAME' with the T3 Code kit"
  CREATED=""
  for k in "${KITS[@]}"; do
    echo "Trying kit: $k"
    if sbx create --name "$NAME" --kit "$k" "$AGENT" "$PROJECT_DIR"; then
      CREATED="$k"; break
    fi
    warn "sbx create failed with that kit."
  done

  if [[ -z "$CREATED" ]]; then
    warn "Non-interactive create didn't work. Falling back to 'sbx run' (interactive)."
    warn "When the agent session opens, type /exit."
    # Read from the terminal directly so this also works when piped via curl | bash.
    read -r -p "Press Enter to continue..." _ </dev/tty
    sbx run --name "$NAME" --kit "${KITS[0]}" "$AGENT" "$PROJECT_DIR" </dev/tty || true
    sandbox_exists \
      || die "Sandbox '$NAME' still doesn't exist. Check 'sbx ls' and the errors above."
    CREATED="${KITS[0]}"
  fi
  echo "Created with kit: $CREATED"
fi

# --- 3b. Make sure this sandbox gets allow-all -------------------------------
# Probe a made-up host: only a "**" allow rule lets it through. If the global
# policy isn't allow-all (e.g. balanced), add a "**" rule scoped to this sandbox.
PROBE="allow-all-probe.invalid"
probe_allowed() { sbx policy check network --sandbox "$NAME" "$PROBE" 2>/dev/null | grep -q '^Allowed:'; }
say "Making sure '$NAME' has allow-all network access"
if probe_allowed; then
  echo "Already allow-all."
else
  sbx policy allow network --sandbox "$NAME" "**" \
    || die "Couldn't add an allow-all rule for '$NAME'."
  probe_allowed || warn "Still not allow-all — a deny rule is overriding it. See: sbx policy ls $NAME --wide"
fi

# --- 4. Keep it running -----------------------------------------------------
# A sandbox started by 'sbx create' or an attached 'sbx run' auto-stops ~30s
# after its last session disconnects, so any SSH hiccup makes T3 Code sit on
# "reconnecting". Starting it detached tells sbx not to auto-stop it.
say "Starting sandbox '$NAME' detached (so it doesn't auto-stop)"
sbx run -d --name "$NAME" >/dev/null || die "Couldn't start '$NAME' detached. Check 'sbx ls'."

# --- 5. SSH ------------------------------------------------------------------
say "Setting up SSH (safe to repeat)"
sbx setup ssh

say "Testing SSH to $HOST"
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new)
ssh "${SSH_OPTS[@]}" "$HOST" 'echo "connected as $(whoami)"' \
  || die "Can't SSH into $HOST. Try 'ssh $HOST' manually to see the error."

# --- 6. Make sure T3 can start inside ---------------------------------------
say "Checking that T3 Code's server can run inside the sandbox"
if ssh "${SSH_OPTS[@]}" "$HOST" 'command -v t3 >/dev/null 2>&1'; then
  echo "t3 is pre-installed — first connection will be fast."
else
  warn "t3 isn't pre-installed. Installing the build toolchain so T3 Code can install it on first connect."
  sbx exec "$NAME" -- sudo apt-get update
  sbx exec "$NAME" -- sudo DEBIAN_FRONTEND=noninteractive apt-get install -y g++ make python3 libatomic1
  sbx exec "$NAME" -- sh -lc 'command -v g++ && command -v make && command -v python3' \
    || die "Toolchain install failed — check the sandbox's network policy."
  warn "Note: this manual install is lost if the sandbox is recreated."
fi

DISK="$(ssh "${SSH_OPTS[@]}" "$HOST" "df -h / | awk 'NR==2 {print \$4}'" 2>/dev/null || echo '?')"
echo "Free disk in sandbox: $DISK"

# --- 6b. Optional: shared queue for heavy commands ---------------------------
# Agents working in parallel can run the sandbox out of memory by building at the
# same time. This adds a 'heavy' command that runs one thing at a time, and tells
# Claude and Codex to use it in their global instructions.
heavy_installed() {
  ssh "${SSH_OPTS[@]}" "$HOST" '[ -x /usr/local/bin/heavy ] \
    && grep -qs "^## Shared sandbox" ~/.claude/CLAUDE.md \
    && grep -qs "^## Shared sandbox" ~/.codex/AGENTS.md'
}

install_heavy() {
  ssh "${SSH_OPTS[@]}" "$HOST" 'bash -s' <<'REMOTE'
set -euo pipefail
command -v flock >/dev/null || { echo "flock not found in the sandbox." >&2; exit 1; }

sudo -n tee /usr/local/bin/heavy >/dev/null <<'HEAVY'
#!/usr/bin/env bash
# Runs one heavy command at a time, shared by every agent in this sandbox.
[ $# -gt 0 ] || { echo "usage: heavy <command>" >&2; exit 2; }
[ -z "$HEAVY_HELD" ] || exec "$@"
export HEAVY_HELD=1
flock -o -w "${HEAVY_WAIT:-60}" -E 75 /tmp/heavy.lock "$@"
code=$?
[ $code -ne 75 ] || echo "heavy: another agent is using the slot. Do other work, then retry." >&2
exit $code
HEAVY
sudo -n chmod 755 /usr/local/bin/heavy </dev/null

RAM="$(awk '/^MemTotal:/ {printf "%.0f", $2 / 1048576}' /proc/meminfo)"
for f in ~/.claude/CLAUDE.md ~/.codex/AGENTS.md; do
  if grep -qs '^## Shared sandbox' "$f"; then continue; fi
  mkdir -p "$(dirname "$f")"
  # Keep what's already there, separated by a blank line.
  if [ -s "$f" ]; then
    [ -z "$(tail -c 1 "$f")" ] || echo >>"$f"
    echo >>"$f"
  fi
  cat >>"$f" <<RULES
## Shared sandbox
Several agents share this machine ($RAM GB RAM).
- Run full builds, full test suites and installs as \`heavy <command>\`, e.g. \`heavy bun run build\`.
- Everything else runs normally: single test files, lint, git, edits.
- Never use heavy for dev servers or watchers.
- Exit code 75 means busy: do other work, then retry. Never skip the check or bypass heavy.
- Stop any server or watcher you started before you finish.
RULES
done
REMOTE
}

say "Shared queue for heavy commands (optional)"
if heavy_installed; then
  echo "Already set up."
else
  REPLY="${HEAVY:-}"
  if [[ -z "$REPLY" ]]; then
    echo "If you run several agents at once, they can build at the same time and run out of memory."
    echo "This adds a 'heavy' command that runs one build, test suite or install at a time, and"
    echo "tells Claude and Codex to use it (in ~/.claude/CLAUDE.md and ~/.codex/AGENTS.md in the sandbox)."
    # Read from the terminal directly so this also works when piped via curl | bash.
    if { exec 3</dev/tty; } 2>/dev/null; then
      read -r -u 3 -p "Set it up? [y/N] " REPLY || REPLY=""
      exec 3<&-
    else
      warn "No terminal to ask on. Set HEAVY=1 to set it up without asking."
    fi
  fi
  if [[ ! "$REPLY" =~ ^([Yy]([Ee][Ss])?|1)$ ]]; then
    echo "Skipped. Rerun this script to add it later."
  elif install_heavy; then
    echo "Done. New agent threads will use it; restart any that are already open."
  else
    warn "Couldn't set up the shared queue. The sandbox still works without it."
  fi
fi

# --- 7. Where is the project inside? ----------------------------------------
# sbx mounts the project at the same absolute path it has on the host.
# (~/workspace exists too but is an empty folder — don't use it.)
# Require a non-empty directory so we never point T3 at an empty folder.
INNER_DIR="$(ssh "${SSH_OPTS[@]}" "$HOST" "
  for d in '$PROJECT_DIR' \"\$HOME/workspace/$(basename "$PROJECT_DIR")\"; do
    [ -d \"\$d\" ] && [ -n \"\$(ls -A \"\$d\" 2>/dev/null)\" ] && { echo \"\$d\"; exit 0; }
  done" 2>/dev/null || true)"
INNER_DIR="${INNER_DIR:-(not found — run: ssh $HOST, then look around with ls)}"

# --- Done: next steps in T3 Code ---------------------------------------------
B=$'\033[1m'; R=$'\033[0m'

say "Sandbox ready. In T3 Code:"
cat <<EOF

  ${B}1.${R} Settings → Connections → Add environment → SSH
     Host: ${B}$HOST${R}   User: ${B}agent${R}

  ${B}2.${R} Add project on environment ${B}$NAME${R}, paste this path (don't browse):
     ${B}$INNER_DIR${R}

  ${B}3.${R} Verify — ask the agent to run: ${B}whoami; uname -s; pwd${R}
     Expect: ${B}agent${R}, ${B}Linux${R}, the path above. Anything else = not sandboxed.

EOF
exit 0
}

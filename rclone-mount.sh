#!/usr/bin/env bash
# Launch the rclone mount described by ~/.config/rclone-mount/config.sh.
#
# Runs in the foreground under a supervisor:
#   macOS   -> launchd (LaunchAgent)
#   Arch    -> systemd --user
#   Windows -> Task Scheduler (Git Bash)
#
# This script only reads the config and launches rclone. Mount options live in
# the config, not here.
set -euo pipefail

# launchd starts LaunchAgents with a minimal PATH, so add Homebrew locations.
# systemd --user and Git Bash already provide a usable PATH.
if [ "$(uname -s)" = "Darwin" ]; then
  export PATH="/opt/homebrew/bin:/usr/local/bin${PATH:+:$PATH}"
fi

CONFIG="${RCLONE_MOUNT_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/rclone-mount/config.sh}"

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
die() { log "ERROR: $*"; exit 1; }

[ -r "$CONFIG" ] || die "config not found: $CONFIG"

# The config is the source of truth; every key used below must be declared there.
# shellcheck source=/dev/null
. "$CONFIG"

[ -n "${REMOTE:-}" ] || die "REMOTE is not set in $CONFIG"
[ -n "${MOUNT:-}" ] || die "MOUNT is not set in $CONFIG"
[ -n "${MOUNT_CMD:-}" ] || die "MOUNT_CMD is not set in $CONFIG"
[ -n "${WAIT_SECONDS:-}" ] || die "WAIT_SECONDS is not set in $CONFIG"
declare -p RCLONE_FLAGS >/dev/null 2>&1 || die "RCLONE_FLAGS is not set in $CONFIG"
case "$(declare -p RCLONE_FLAGS 2>/dev/null)" in
  "declare -a"*) ;;
  *) die "RCLONE_FLAGS must be a bash array in $CONFIG" ;;
esac
RC_ADDR="${RC_ADDR:-}"
LOG_FILE="${LOG_FILE:-}"

command -v rclone >/dev/null 2>&1 || die "rclone not found in PATH"

mkdir -p "$MOUNT"

PLATFORM=""
PLATFORM_FLAGS=()
NATIVE_MOUNT="$MOUNT"

case "$(uname -s)" in
  Darwin)
    PLATFORM=darwin
    ;;
  Linux)
    if grep -qi microsoft /proc/version 2>/dev/null; then
      die "WSL detected: run this in Git Bash on Windows, not WSL"
    fi
    PLATFORM=linux
    ;;
  MINGW*|MSYS*|CYGWIN*)
    PLATFORM=windows
    NATIVE_MOUNT="$(cygpath -m "$MOUNT")"
    PLATFORM_FLAGS+=(--no-console)
    ;;
  *)
    die "unsupported OS: $(uname -s)"
    ;;
esac

if [ -n "$LOG_FILE" ]; then
  mkdir -p "$(dirname "$LOG_FILE")"
  exec >>"$LOG_FILE" 2>&1
fi

# RC_ADDR is used on Windows only; macOS/Linux rely on the supervisor.
if [ "$PLATFORM" = windows ] && [ -n "$RC_ADDR" ]; then
  PLATFORM_FLAGS+=(--rc --rc-addr "$RC_ADDR" --rc-no-auth)
  # Ask a previous instance to unmount (stale mount after a crash).
  rclone rc mount/unmount mountPoint="$NATIVE_MOUNT" \
    --rc-addr "$RC_ADDR" >/dev/null 2>&1 || true
fi

# Wait until the remote is reachable (network may come up after login).
waited=0
while [ "$waited" -lt "$WAIT_SECONDS" ]; do
  if rclone lsd "$REMOTE" >/dev/null 2>&1; then
    break
  fi
  sleep 2
  waited=$((waited + 2))
done

if [ "$PLATFORM" = darwin ] || [ "$PLATFORM" = linux ]; then
  if grep -qF " on ${MOUNT} " < <(mount); then
    if [ "$PLATFORM" = darwin ]; then
      diskutil unmount force "$MOUNT" >/dev/null 2>&1 || true
    else
      fusermount3 -u "$MOUNT" >/dev/null 2>&1 \
        || fusermount -u "$MOUNT" >/dev/null 2>&1 \
        || true
    fi
  fi
fi

ARGS=("$MOUNT_CMD" "$REMOTE" "$NATIVE_MOUNT")
if [ ${#RCLONE_FLAGS[@]} -gt 0 ]; then
  ARGS+=("${RCLONE_FLAGS[@]}")
fi
if [ ${#PLATFORM_FLAGS[@]} -gt 0 ]; then
  ARGS+=("${PLATFORM_FLAGS[@]}")
fi

if [ "$PLATFORM" != windows ]; then
  exec rclone "${ARGS[@]}"
fi

# Windows: Task Scheduler does not restart rclone, so the launcher does.
# Keep bash as the task's main process and restart rclone on failure.
STATE_DIR="$HOME/.local/state/rclone-mount"
PID_FILE="$STATE_DIR/rclone-mount.pid"
mkdir -p "$STATE_DIR"

if [ -f "$PID_FILE" ]; then
  old="$(cat "$PID_FILE" 2>/dev/null || true)"
  if [ -n "$old" ] && kill -0 "$old" 2>/dev/null; then
    log "already running (pid $old)"
    exit 0
  fi
fi
echo $$ > "$PID_FILE"
trap 'rm -f "$PID_FILE"' EXIT INT TERM

while :; do
  set +e
  rclone "${ARGS[@]}"
  rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    exit 0
  fi
  log "rclone exited ($rc), restarting in 5s"
  sleep 5
done

#!/usr/bin/env bash
# Remove the rclone "cloud" mount service.
#
#   macOS   -> LaunchAgent + logs
#   Arch    -> systemd --user unit
#   Windows -> Scheduled task "rclone-mount"
#
# Usage:
#   ./uninstall.sh
#   PURGE_CONFIG=1 ./uninstall.sh   # also remove ~/.config/rclone-mount
#   PURGE_REMOTE=1 ./uninstall.sh   # also remove the rclone remote
set -euo pipefail

CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/rclone-mount/config.sh"
APP_DIR="$HOME/.local/share/rclone-mount"
SERVICE_LABEL="local.rclone.mount"
SERVICE_NAME="rclone-mount"
TASK_NAME="rclone-mount"
PURGE_CONFIG="${PURGE_CONFIG:-0}"
PURGE_REMOTE="${PURGE_REMOTE:-0}"

MOUNT="$HOME/cloud"
REMOTE=""
RC_ADDR=""
if [ -r "$CONFIG" ]; then
  # shellcheck source=/dev/null
  . "$CONFIG"
fi

say() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

OS="$(uname -s)"
case "$OS" in
  Darwin) PLATFORM=darwin ;;
  Linux) PLATFORM=linux ;;
  MINGW*|MSYS*|CYGWIN*) PLATFORM=windows ;;
  *) die "unsupported OS: $OS" ;;
esac

# ---------------------------------------------------------------------------
# 1. stop the service
# ---------------------------------------------------------------------------
case "$PLATFORM" in
  darwin)
    say "stopping LaunchAgent ${SERVICE_LABEL}"
    launchctl bootout "gui/$(id -u)/${SERVICE_LABEL}" 2>/dev/null || true
    rm -f "$HOME/Library/LaunchAgents/${SERVICE_LABEL}.plist"
    rm -f "$HOME/Library/Logs/rclone-mount.out.log" \
          "$HOME/Library/Logs/rclone-mount.err.log"
    ;;
  linux)
    say "stopping systemd unit ${SERVICE_NAME}"
    systemctl --user disable --now "${SERVICE_NAME}.service" 2>/dev/null || true
    rm -f "$HOME/.config/systemd/user/${SERVICE_NAME}.service"
    systemctl --user daemon-reload 2>/dev/null || true
    ;;
  windows)
    say "stopping scheduled task ${TASK_NAME}"
    if command -v rclone >/dev/null 2>&1 && [ -n "$RC_ADDR" ]; then
      rclone rc mount/unmount mountPoint="$(cygpath -m "$MOUNT")" \
        --rc-addr "$RC_ADDR" >/dev/null 2>&1 || true
      sleep 2
    fi
    schtasks //End //TN "$TASK_NAME" 2>/dev/null || true
    schtasks //Delete //TN "$TASK_NAME" //F 2>/dev/null || true
    ;;
esac

# ---------------------------------------------------------------------------
# 2. unmount fallback
# ---------------------------------------------------------------------------
if [ "$PLATFORM" != windows ] && grep -qF " on ${MOUNT} " < <(mount); then
  say "unmounting ${MOUNT}"
  if [ "$PLATFORM" = darwin ]; then
    diskutil unmount force "$MOUNT" >/dev/null 2>&1 || true
  else
    fusermount3 -u "$MOUNT" >/dev/null 2>&1 \
      || fusermount -u "$MOUNT" >/dev/null 2>&1 \
      || true
  fi
fi

# ---------------------------------------------------------------------------
# 3. remove installed files
# ---------------------------------------------------------------------------
say "removing ${APP_DIR}"
rm -rf "$APP_DIR"

if [ "$PURGE_REMOTE" = "1" ] && command -v rclone >/dev/null 2>&1 && [ -n "$REMOTE" ]; then
  say "removing rclone remote '${REMOTE%:}'"
  rclone config delete "${REMOTE%:}" 2>/dev/null || true
fi

if [ "$PURGE_CONFIG" = "1" ]; then
  say "removing ${CONFIG}"
  rm -f "$CONFIG"
  rmdir "$(dirname "$CONFIG")" 2>/dev/null || true
fi

rmdir "$MOUNT" 2>/dev/null || true
say "done"

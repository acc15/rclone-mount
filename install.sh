#!/usr/bin/env bash
# Install the rclone mount service and a default config.
#
#   macOS   -> LaunchAgent  ~/Library/LaunchAgents/local.rclone.mount.plist
#   Arch    -> systemd --user unit  ~/.config/systemd/user/rclone-mount.service
#   Windows -> Task Scheduler task "rclone-mount" (run this from Git Bash)
#
# This script installs nothing and starts nothing:
#   - it checks dependencies and exits if something is missing;
#   - it writes ~/.config/rclone-mount/config.sh if it does not exist;
#   - it installs the launcher and registers the service for login.
#
# After it finishes: edit the config, make sure the rclone remote it points to
# exists, then start the service.
#
# Usage:
#   ./install.sh
#   ./install.sh --force-config    # overwrite the config with config.example
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/rclone-mount/config.sh"
CONFIG_DIR="$(dirname "$CONFIG")"
APP_DIR="$HOME/.local/share/rclone-mount"
SERVICE_LABEL="local.rclone.mount"
SERVICE_NAME="rclone-mount"
TASK_NAME="rclone-mount"

say() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

FORCE_CONFIG=0
for arg in "$@"; do
  case "$arg" in
    --force-config) FORCE_CONFIG=1 ;;
    -h|--help)
      sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) die "unknown argument: $arg" ;;
  esac
done

[ -f "$SCRIPT_DIR/rclone-mount.sh" ] || die "rclone-mount.sh not found next to install.sh"
[ -f "$SCRIPT_DIR/config.example" ] || die "config.example not found next to install.sh"

OS="$(uname -s)"
case "$OS" in
  Darwin) PLATFORM=darwin ;;
  Linux)
    if grep -qi microsoft /proc/version 2>/dev/null; then
      die "WSL detected: run this in Git Bash on Windows, not WSL"
    fi
    PLATFORM=linux
    ;;
  MINGW*|MSYS*|CYGWIN*) PLATFORM=windows ;;
  *) die "unsupported OS: $OS" ;;
esac

# ---------------------------------------------------------------------------
# 1. dependencies (check only, never install)
# ---------------------------------------------------------------------------
say "checking dependencies"
command -v rclone >/dev/null 2>&1 || die "rclone not found in PATH"
rclone version >/dev/null 2>&1 || die "rclone is not runnable"

case "$PLATFORM" in
  darwin)
    rclone nfsmount --help >/dev/null 2>&1 || \
      die "rclone is too old: nfsmount is not supported (need >= 1.67)"
    ;;
  linux)
    command -v fusermount3 >/dev/null 2>&1 || command -v fusermount >/dev/null 2>&1 || \
      die "FUSE helper not found; install fuse3 (e.g. sudo pacman -S fuse3)"
    ;;
  windows)
    command -v cygpath >/dev/null 2>&1 || die "cygpath not found; run this in Git Bash"
    command -v schtasks.exe >/dev/null 2>&1 || die "schtasks.exe not found"
    command -v powershell.exe >/dev/null 2>&1 || die "powershell.exe not found"
    winfsp_ok=0
    for d in "/c/Program Files (x86)/WinFsp" "/c/Program Files/WinFsp"; do
      if ls "$d"/bin/winfsp-*.dll >/dev/null 2>&1; then
        winfsp_ok=1
      fi
    done
    [ "$winfsp_ok" -eq 1 ] || \
      die "WinFsp not found; install it from https://winfsp.dev/ and re-run"
    ;;
esac

# ---------------------------------------------------------------------------
# 2. config (created once; never overwritten unless --force-config)
# ---------------------------------------------------------------------------
mkdir -p "$CONFIG_DIR"
if [ ! -f "$CONFIG" ] || [ "$FORCE_CONFIG" -eq 1 ]; then
  say "writing default config to ${CONFIG}"
  cp "$SCRIPT_DIR/config.example" "$CONFIG"
  if [ "$PLATFORM" = darwin ]; then
    # The installer chooses the mount subcommand; the launcher does not guess.
    tmp_config="$(mktemp "${TMPDIR:-/tmp}/rclone-mount-config.XXXXXX")"
    sed 's/^MOUNT_CMD=.*/MOUNT_CMD="nfsmount"/' "$CONFIG" > "$tmp_config"
    mv "$tmp_config" "$CONFIG"
  fi
  if [ "$PLATFORM" = windows ]; then
    cat >> "$CONFIG" <<'EOF'

# Windows default
LOG_FILE="$HOME/.local/state/rclone-mount/rclone-mount.log"
EOF
  fi
  chmod 600 "$CONFIG" 2>/dev/null || true
else
  say "keeping existing config ${CONFIG}"
fi

# ---------------------------------------------------------------------------
# 3. launcher
# ---------------------------------------------------------------------------
say "installing ${APP_DIR}/rclone-mount.sh"
mkdir -p "$APP_DIR"
cp "$SCRIPT_DIR/rclone-mount.sh" "$APP_DIR/rclone-mount.sh"
chmod 755 "$APP_DIR/rclone-mount.sh"

# ---------------------------------------------------------------------------
# 4. service (register for login; do not start)
# ---------------------------------------------------------------------------
if [ "$PLATFORM" = darwin ]; then
  PLIST="$HOME/Library/LaunchAgents/${SERVICE_LABEL}.plist"
  LOG_DIR="$HOME/Library/Logs"
  mkdir -p "$HOME/Library/LaunchAgents" "$LOG_DIR"

  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${SERVICE_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>${APP_DIR}/rclone-mount.sh</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>RCLONE_MOUNT_CONFIG</key>
    <string>${CONFIG}</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>10</integer>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>StandardOutPath</key>
  <string>${LOG_DIR}/rclone-mount.out.log</string>
  <key>StandardErrorPath</key>
  <string>${LOG_DIR}/rclone-mount.err.log</string>
</dict>
</plist>
EOF
  say "LaunchAgent installed (not started)"

elif [ "$PLATFORM" = linux ]; then
  UNIT_DIR="$HOME/.config/systemd/user"
  UNIT="$UNIT_DIR/${SERVICE_NAME}.service"
  mkdir -p "$UNIT_DIR"

  cat > "$UNIT" <<EOF
[Unit]
Description=rclone mount
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
Environment="RCLONE_MOUNT_CONFIG=${CONFIG}"
ExecStart="${APP_DIR}/rclone-mount.sh"
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
EOF

  systemctl --user daemon-reload
  systemctl --user enable "${SERVICE_NAME}.service"
  # Start at boot even without an interactive login (best effort).
  loginctl enable-linger "$USER" 2>/dev/null || true
  say "systemd unit ${SERVICE_NAME} enabled (not started)"

else
  TASK_XML="$(mktemp "${TMPDIR:-/tmp}/rclone-mount.XXXXXX.xml")"

  if [ -n "${EXEPATH:-}" ]; then
    GIT_ROOT="$(cygpath -u "$EXEPATH")"
    BASH_WIN="$(cygpath -w "$GIT_ROOT/bin/bash.exe")"
  else
    BASH_WIN="$(cygpath -w "$(command -v bash)")"
  fi
  TASK_USER="$(whoami)"
  LAUNCHER_SH="$APP_DIR/rclone-mount.sh"

  xml_escape() {
    printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
  }
  BASH_WIN_X="$(xml_escape "$BASH_WIN")"
  LAUNCHER_X="$(xml_escape "$LAUNCHER_SH")"
  TASK_USER_X="$(xml_escape "$TASK_USER")"

  cat > "$TASK_XML" <<EOF
<?xml version="1.0"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>rclone mount at login</Description>
  </RegistrationInfo>
  <Triggers>
    <LogonTrigger>
      <Enabled>true</Enabled>
      <UserId>${TASK_USER_X}</UserId>
    </LogonTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <StartWhenAvailable>true</StartWhenAvailable>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Hidden>false</Hidden>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>${BASH_WIN_X}</Command>
      <Arguments>-lc "exec '${LAUNCHER_X}'"</Arguments>
    </Exec>
  </Actions>
</Task>
EOF

  say "registering scheduled task ${TASK_NAME}"
  if ! powershell.exe -NoProfile -ExecutionPolicy Bypass -Command \
    "Register-ScheduledTask -TaskName '${TASK_NAME}' -Xml (Get-Content -Raw -LiteralPath '$(cygpath -w "$TASK_XML")') -Force | Out-Null"; then
    rm -f "$TASK_XML"
    die "failed to register scheduled task ${TASK_NAME}"
  fi
  rm -f "$TASK_XML"
  say "scheduled task ${TASK_NAME} registered (not started)"
fi

# ---------------------------------------------------------------------------
# 5. next steps
# ---------------------------------------------------------------------------
if [ "$PLATFORM" = darwin ]; then
  START_HINT="launchctl bootstrap gui/\$(id -u) ${HOME}/Library/LaunchAgents/${SERVICE_LABEL}.plist
  restart:  launchctl kickstart -k gui/\$(id -u)/${SERVICE_LABEL}"
  LOG_HINT="${HOME}/Library/Logs/rclone-mount.*.log"
elif [ "$PLATFORM" = linux ]; then
  START_HINT="systemctl --user start ${SERVICE_NAME}
  restart:  systemctl --user restart ${SERVICE_NAME}"
  LOG_HINT="journalctl --user -u ${SERVICE_NAME} -f"
else
  START_HINT="schtasks //Run //TN ${TASK_NAME}
  restart:  schtasks //End //TN ${TASK_NAME} ; schtasks //Run //TN ${TASK_NAME}"
  LOG_HINT="LOG_FILE from ${CONFIG}"
fi

cat <<EOF

Done.

Config:   ${CONFIG}
Launcher: ${APP_DIR}/rclone-mount.sh

Next:
  1. Edit the config: REMOTE, MOUNT, RCLONE_FLAGS.
  2. Make sure the rclone remote it points to exists (see rclone config).
  3. Start the service:
  ${START_HINT}

Logs:     ${LOG_HINT}

Uninstall:  ./uninstall.sh
EOF

# rclone-mount — rclone mount as a login service

Mounts an rclone remote at `~/cloud` and keeps it mounted:

- **macOS** — `rclone nfsmount` (built-in NFS, no FUSE, no kext) + LaunchAgent;
- **Arch Linux** — `rclone mount` (FUSE) + `systemd --user`;
- **Windows 11** — `rclone mount` (WinFsp) + Task Scheduler, run from Git Bash.

One config, one launcher. Mount options live in the config, not in the scripts.

## Files

| File | Purpose |
|---|---|
| `rclone-mount.sh` | Launcher: reads the config, waits for the network, mounts, runs in the foreground. |
| `config.example` | Documented config template. |
| `install.sh` | Checks dependencies, creates the remote, writes the config, installs and starts the service. |
| `uninstall.sh` | Stops the service, unmounts, removes installed files. |
| `.gitattributes` | Keeps shell scripts and configs LF on Windows. |

## Prerequisites

`install.sh` **does not install anything**. It checks and exits if something is missing.

| OS | Needed |
|---|---|
| macOS | `rclone` (≥ 1.67, with `nfsmount`) |
| Arch | `rclone`, `fuse3` |
| Windows | Git for Windows (Git Bash), `rclone`, [WinFsp](https://winfsp.dev/) |

`rclone` must be on `PATH` for the user that runs the service. On Windows, that is the same user that logs in.

The rclone remote is your responsibility: `install.sh` does not create it (see [Remote](#remote)).

Install the dependencies yourself, for example:

```bash
# macOS
brew install rclone

# Arch
sudo pacman -S rclone fuse3

# Windows (PowerShell, then reopen Git Bash)
winget install Rclone.Rclone
winget install WinFsp.WinFsp
winget install Git.Git
```

## Install

### macOS / Arch

```bash
cd ~/dev/rclone-mount
chmod +x *.sh
./install.sh
```

### Windows

Run this **in Git Bash**, not in WSL and not in PowerShell:

```bash
cd ~/dev/rclone-mount
chmod +x *.sh
./install.sh
```

`install.sh` does not create the rclone remote and does not start the service. It only writes the default config (if missing), installs the launcher, and registers the service to start at login.

To overwrite an existing config with the template:

```bash
./install.sh --force-config
```

## Remote

Create the remote yourself, or reuse an existing one. Its name must match `REMOTE` in the config; the default is `cloud:`.

Interactive:

```bash
rclone config
# n) new remote
# name: cloud
# storage: mailru
# user: you@mail.ru
# pass: app password with "Full access to Mail, Cloud and Calendar"
```

Non-interactive:

```bash
rclone config create cloud mailru \
  user 'you@mail.ru' pass 'app-password' \
  speedup_enable false --obscure --non-interactive
```

For a different name, create that remote and set `REMOTE="name:"` in the config.

## Start

After editing the config and creating the remote:

```bash
# macOS
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.rclone.mount.plist

# Arch
systemctl --user start rclone-mount

# Windows (Git Bash)
schtasks //Run //TN rclone-mount
```

The service is already registered for login: macOS loads the LaunchAgent, the Arch unit is enabled, and the Windows task has a logon trigger.

## Config

`~/.config/rclone-mount/config.sh` is sourced by the launcher. Edit it, then start or restart the service.

```sh
REMOTE="cloud:"          # remote to mount, must end with ':'
MOUNT="$HOME/cloud"      # mount point
MOUNT_CMD="mount"        # nfsmount on macOS; install.sh writes the right value
WAIT_SECONDS=60          # wait for the remote at startup
RC_ADDR="127.0.0.1:5573" # used on Windows only; macOS/Linux ignore it
LOG_FILE=""              # empty = supervisor captures output

RCLONE_FLAGS=(
  --vfs-cache-mode full
  --vfs-write-back 3s
  --dir-cache-time 5s
  --vfs-cache-max-size 500M
  --vfs-read-chunk-size 128M
  --vfs-read-chunk-size-limit 0
  --log-level INFO
)
```

One array element = one argument. Do not combine `--flag value` into a single string.

`install.sh` writes the config only if it does not exist, so your edits survive reinstalls.

## Use

Put the KeePass database at:

```
~/cloud/passwords.kdbx
```

On Windows: `C:\Users\<you>\cloud\passwords.kdbx`.

Open it in KeePassXC. Saves are uploaded about 3 seconds after the file is closed. The VFS uses `--vfs-cache-mode full`: the first open after a remote change downloads the file once, later reads come from the local cache. External changes become visible within ~5–10 seconds.

**Use an ASCII filename.** Names containing `й`, `ё`, `ä`, `é` and similar are stored by macOS in NFD form, which the Mail.ru API rejects; such a file stays in the local cache and never uploads.

## Where things live

### macOS

| Path | What |
|---|---|
| `~/cloud` | mount point |
| `~/.config/rclone-mount/config.sh` | config |
| `~/.local/share/rclone-mount/rclone-mount.sh` | installed launcher |
| `~/Library/LaunchAgents/local.rclone.mount.plist` | LaunchAgent |
| `~/Library/Logs/rclone-mount.out.log`, `.err.log` | logs |
| `~/.config/rclone/rclone.conf` | rclone remote |

### Arch

| Path | What |
|---|---|
| `~/cloud` | mount point |
| `~/.config/rclone-mount/config.sh` | config |
| `~/.local/share/rclone-mount/rclone-mount.sh` | installed launcher |
| `~/.config/systemd/user/rclone-mount.service` | systemd user unit |
| `journalctl --user -u rclone-mount -f` | logs |
| `~/.config/rclone/rclone.conf` | rclone remote |

### Windows

| Path | What |
|---|---|
| `C:\Users\<you>\cloud` | mount point |
| `C:\Users\<you>\.config\rclone-mount\config.sh` | config |
| `C:\Users\<you>\.local\share\rclone-mount\rclone-mount.sh` | installed launcher |
| Task Scheduler → `rclone-mount` | logon task |
| `C:\Users\<you>\.local\state\rclone-mount\rclone-mount.log` | log |
| `%APPDATA%\rclone\rclone.conf` | rclone remote |

## Manage

macOS:

```bash
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.rclone.mount.plist  # first start
launchctl print gui/$(id -u)/local.rclone.mount | grep -E 'state|pid'
launchctl kickstart -k gui/$(id -u)/local.rclone.mount   # restart
tail -f ~/Library/Logs/rclone-mount.out.log
```

Arch:

```bash
systemctl --user start rclone-mount     # first start
systemctl --user status rclone-mount
systemctl --user restart rclone-mount
journalctl --user -u rclone-mount -f
```

Windows (Git Bash):

```bash
schtasks //Query //TN rclone-mount //FO LIST
schtasks //End //TN rclone-mount
schtasks //Run //TN rclone-mount
tail -f ~/.local/state/rclone-mount/rclone-mount.log
```

After editing the config, restart the service. No reinstall is needed.

## Windows notes

- WinFsp is a signed kernel-mode filesystem driver. It is the only third-party driver in this setup; there is no user-mode alternative for `rclone mount`.
- The launcher restarts rclone if it exits with an error, and uses a PID file to avoid a second instance.
- `RC_ADDR=127.0.0.1:5573` enables `rclone rc mount/unmount` for graceful stop on Windows. macOS/Linux ignore it. If you remove it, graceful stop falls back to ending the task.
- `--no-console` is added automatically on Windows to hide the rclone console.
- `install.sh` registers the task but does not start it. Start it with `schtasks //Run //TN rclone-mount`; after that it also starts at logon, in the user session. A brief console flash may occur before rclone hides it.

## Uninstall

```bash
./uninstall.sh                    # keep config and rclone remote
PURGE_CONFIG=1 ./uninstall.sh     # also remove ~/.config/rclone-mount
PURGE_REMOTE=1 ./uninstall.sh     # also remove the rclone remote
```

## Notes

- The mount needs the network at save time. If the connection drops, rclone retries the upload.
- Two devices editing the same database at once = last write wins. Keep KeePassXC backups and use merge if it happens.
- This is the *mount* model: no manual `rclone copy` or `bisync` step.
- On Windows, a kernel driver (WinFsp) is unavoidable for a real folder mount. The alternative is a WebDAV drive, which is a different and more fragile model.

## License

MIT. See [LICENSE](LICENSE).

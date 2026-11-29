# Cleanup rules

Which orphan processes are candidates, the ignore file, and which caches are protected. Back to the [README](../README.md).

## Orphan Processes

The `orphan` module reports by default and never ends a process unless you set `MAC_OPS_ORPHAN_ACTION=term`. A process is a candidate only if all of these hold:

- its parent is PID 1 and it is owned by the current user
- it is not managed by launchd (its PID is not in `launchctl list`)
- it has no controlling terminal and its executable is not inside a `.app` bundle
- neither it nor any ancestor or descendant is a terminal, shell, tmux, or coding-agent session
- it is not part of mac-ops' own process tree and is not security software
- it has no child process (something may still depend on it)
- its executable is not a user daemon started on purpose: `gpg-agent`, `ssh-agent`, `ollama`, `limactl`, `colima`, `qemu-system-*`, `pm2` (and node running as a pm2 God daemon), `emacs`, `tmux`, `screen`, `mosh-server`, `syncthing`, `rclone`, `cloudflared`, `ngrok`, `tailscaled`, databases (`postgres`, `mysqld`, `mariadbd`, `redis-server`, `mongod`), web servers (`nginx`, `httpd`, `caddy`), container engines (`dockerd`, `containerd`, `podman`), `jupyter*`, `code-server`, and a few more
- it passes the system path, protected process, and ignore file rules, and has run for `MAC_OPS_ORPHAN_MIN_RUNNING_HOURS` or more (a whole number of at least 1; any other value logs a warning and uses 24)

Each candidate is logged with its PID, uptime, memory, executable, and the checks it passed. All name rules compare the executable, not the command-line arguments. With `MAC_OPS_ORPHAN_ACTION=term`, the PID is re-checked right before the signal (same start time, same executable, and the full candidate rule run again on a fresh `ps` row) and only SIGTERM is sent, never SIGKILL. Each SIGTERM actually sent is counted in the run's processes figure; dry-run and report mode count none.

> **Warning:** The daemon list cannot know every tool. Before you turn on `MAC_OPS_ORPHAN_ACTION=term`, run the module in report mode, and put every long-running tool you start by hand (local servers, agents, tunnels, VMs) in `~/.mac-ops/ignore`.

## Ignore File

Create `~/.mac-ops/ignore` to permanently exempt specific apps, processes, or paths from cleanup:

```ini
# ~/.mac-ops/ignore
# Lines starting with # are comments. Empty lines are ignored.
# Glob patterns are supported (*, **, ?).

[bundle]
# Bundle ID patterns — skipped by orphan-app-cleanup
# com.mycompany.*
# com.example.DevBuild

[process]
# Process name patterns — skipped by zombie-killer and orphan-killer
# my-custom-daemon
# MyVendorHelper*

[path]
# Path patterns — skipped by all file-based cleanup modules
# ~/work/.cache
# ~/projects/my-project
```

Copy `config/ignore.example` as a starting template.

A `[process]` pattern is matched against the executable name and its full path (for example `/opt/tool/bin/tool`) by both zombie-killer and orphan-killer. `[path]` patterns apply to the file modules only; put an executable path under `[process]` to protect a process. If the ignore file exists but cannot be read (permissions, a directory), the run logs an ERROR naming it and stops before any module.

A short example that adds one rule of each kind:

```bash
cat >> ~/.mac-ops/ignore <<'IGNORE'
[path]
~/work/.cache
[bundle]
com.example.*
[process]
my-dev-server
IGNORE
```

## Cache Protection Policy

The cache cleanup module includes **smart protection** to prevent accidental deletion of active application data:

1. ✅ **Apple system caches** (`com.apple.*`) - Always protected
2. ✅ **Installed applications** - Caches of installed apps are protected. "Installed" is the same set the orphan-app module uses (`/Applications`, `~/Applications`, `/System/Applications`, Spotlight, Homebrew Caskroom, launchd labels, and helpers/login items nested inside apps) plus every `*.app` (symbolic links included) in `/Applications` and `~/Applications`. A cache folder is protected when its name is an installed bundle ID, a sub-identifier of one (`com.example.app.helper`) or has the same vendor (`com.example.*`), compared case-insensitively
3. ✅ **Running applications** - Caches of running apps are protected, with the check the tmp module uses: bundle ID, sub-identifier, vendor or app name (`Telegram`), case-insensitive; nothing is moved when the running-app list cannot be read
4. ✅ **Recently used caches** - Caches accessed within `MAC_OPS_CACHE_RECENT_DAYS` (default: 7 days) are protected
5. ✅ **Orphan caches only** - Only caches from uninstalled/inactive apps older than `MAC_OPS_CACHE_MAX_AGE_DAYS` (default: 30 days) are cleaned
6. ✅ **Not-a-cache folders** - `ms-playwright`, `ms-playwright-mcp` and `JetBrains` are never moved, with one exception: JetBrains Toolbox installer DMGs (`JetBrains/Toolbox/download/*.dmg`, regular files only) older than `MAC_OPS_CACHE_RECENT_DAYS` by the newer of mtime and ctime, and not open. `Toolbox/backup` (rollback builds), the IDE cache folders and every other file stay

This ensures your login sessions, preferences, and active app data are never touched during cleanup.

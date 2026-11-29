# mac-ops

**Hourly macOS cleanup that is safe by default: old caches, temp files and logs go to its own trash for 72 hours, and anything riskier is only reported.**

[![CI](https://github.com/seunggabi/mac-ops/actions/workflows/ci.yml/badge.svg)](https://github.com/seunggabi/mac-ops/actions/workflows/ci.yml)
[![Latest Release](https://img.shields.io/github/v/release/seunggabi/mac-ops?color=blue)](https://github.com/seunggabi/mac-ops/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](https://opensource.org/licenses/MIT)

> Want a one-time checkup with an AI agent instead of a background job? See [mac-optimize](https://github.com/seunggabi/mac-optimize), which installs nothing (more under [Related](#related)).

mac-ops is a zsh CLI with no dependencies outside macOS. Once you enable it, launchd runs it every hour. With the default settings:

- **It moves to its trash** (modules `cache`, `tmp`, `log`, `orphan-app`): caches in `~/Library/Caches` of apps that are not installed or running, untouched for 30 days, temp files you own under `/private/var/folders` and old crash reports, logs older than 7 days and diagnostic reports older than 30 days, and the caches and saved window state of apps you have removed. Items that are open, belong to a running app, were used recently or belong to security software are skipped.
- **It only reports**: settings and data folders of removed apps (`~/Library/Application Support`, `Preferences`, `Containers`, `HTTPStorages`, `WebKit`). They move only if you set `Modules.orphan-app-cleanup.DataAction` to `trash`.
- **It leaves off**: `brew` (deletes permanently), `dev`, `browser`, `docker`, `zombie` and `orphan`. Even when enabled, `docker`, `zombie` and `orphan` only report until you choose their action.
- **You can undo it**: moved items stay in `~/.mac-ops/.trash/` for 72 hours. `mac-ops restore <path>` puts one back, and `mac-ops restore --run <run-id>` puts back everything one run moved.

## Quick Start

```bash
brew install seunggabi/tap/mac-ops   # 1. install
mac-ops run --dry-run                # 2. preview: lists what a run would move, moves nothing
mac-ops install                      # 3. enable the hourly job
```

Read the preview before step 3. For the scheduled job, macOS may require Full Disk Access (see [Full Disk Access](#full-disk-access-permission-required)).

From source instead of Homebrew:

```bash
git clone https://github.com/seunggabi/mac-ops.git
cd mac-ops
export PATH="$PWD/bin:$PATH"  # or use ./bin/mac-ops instead of mac-ops
```

## What a run looks like

These examples are assembled from the output formats in v1.5.0 and its test fixtures. They were not captured from a real machine; paths, times, sizes and run IDs are made up.

**Preview** (`mac-ops run --dry-run`, excerpt; a before/after report follows):

```
[2026-11-28 10:15:02] [INFO] Starting parallel execution of file cleanup modules (timeout: 300s per module)
[2026-11-28 10:15:02] [INFO] Module brew-cleanup is disabled, skipped. To enable it set Modules.brew-cleanup.Enabled to true in /Users/you/.mac-ops/config.plist, or MAC_OPS_MODULE_BREW_CLEANUP_ENABLED=true (run once: mac-ops run --module=brew)
[2026-11-28 10:15:04] [INFO] [DRY_RUN] Will move to trash: /Users/you/Library/Caches/com.example.OldApp (reason: cache-expired)
[2026-11-28 10:15:05] [INFO] [DRY_RUN] Will move to trash: /Users/you/Library/Logs/ExampleApp/sync.log (reason: log-expired)
[2026-11-28 10:15:07] [INFO] Orphan app data reported, not moved: /Users/you/Library/Application Support/com.example.RemovedApp (settings/data location, set MAC_OPS_ORPHAN_APP_DATA_ACTION=trash to move)
```

**Result** (`mac-ops status`, the health section at the top):

```
=== Health ===
Last run:         2026-11-28T10:15:00Z UTC (20261128T101500-12345, scheduled)
Exit status:      0 (ok)
Errors/warnings:  0 errors, 2 warnings
Data items moved: 0 (settings/app data)
Run lock:         none
Agent com.mac-ops.cleanup: loaded
Agent com.mac-ops.monitor: not installed

=== mac-ops Trash Status ===
Total items: 12
Total size:  1.4 GB (indexed; moved to trash, pending purge - not reclaimed yet)
On disk:     1.4 GB (du of /Users/you/.mac-ops/.trash)
Next expire: 2026-11-30T10:15:04Z
Version:     1.5.3 (last real run or purge)
Ignored:     1 index record (trash path not inside the trash; never purged or
             restored, not in the counts above) - check or remove by hand: /Users/you/.mac-ops/.trash/.index.json
```

`Version:` is the mac-ops version of the last real run or purge (`none recorded` before the first one). `Ignored:` appears only when the index holds records whose trash path is not inside the trash.

When the last scheduled run failed, the agent is not loaded, or the job is overdue, the first line is an `[ALERT] ...` line instead.

**History** (`mac-ops runs`):

```
RUN ID                   STARTED (UTC)         STATUS         ITEMS   DATA ERRORS  WARNS
20261128T111500-23456    2026-11-28T11:15:00Z  ok                 3      0      0      0
20261128T101500-12345    2026-11-28T10:15:00Z  ok                12      0      0      2
20261128T091500-11211    2026-11-28T09:15:00Z  failed(1)          0      0      1      0
```

**Undo** (`mac-ops restore --run 20261128T101500-12345 --dry-run`, then without `--dry-run`):

```
WOULD RESTORE: /Users/you/Library/Caches/com.example.OldApp
WOULD RESTORE: /Users/you/Library/Logs/ExampleApp/sync.log
...
Run 20261128T101500-12345: 12 would be restored, 0 refused, 0 failed, 0 no longer in the trash
```

A real restore prints `RESTORED: <path>` for each item. It prints `REFUSED (destination exists): <path>` for an item whose original location exists again, leaves that item in the trash, and exits non-zero. A refused item is kept in the trash for a full retention period (72 hours) from the refusal, never less than it already had; the log line `Restore refused: the trashed copy is kept until <time>: <trash path>` says until when and where, so you can compare the two copies by hand. Compare the two copies first (key files, counts, sizes, modification times): the live copy is often newer, for example data an app or a sync service has already rebuilt, and moving it aside to let the restore through replaces it with the older trashed copy. Only when the trashed copy is the one you want, move the live copy aside (do not delete it) and run the restore again. `status` and `list-trash` show how many items are in that state.

## Command reference

This matches `mac-ops help`. The last column says what each command changes on disk or which processes it signals. Apart from that, most commands create `~/.mac-ops` if it is missing and append to its log; `status`, `runs`, `list-trash`, `help` and `version` write nothing.

| Command | What it does | Changes |
|---|---|---|
| `run` | Run the enabled modules (the default command) | Moves items to the trash and purges expired trash items. Opt-in only: `brew` and Docker `prune` delete permanently, `zombie`/`orphan` with an action send signals |
| `run --dry-run` | Preview a run. If another run holds the lock, nothing is previewed: it says so on stderr (holder PID, lock age) and exits 1 | Nothing moved, deleted or signalled |
| `analyze` | Disk space report of the cleanup targets | Read-only |
| `monitor` / `monitor show` / `monitor --hours` | Memory and CPU dashboard from the 7-day history (`--hours`: hourly sparklines; after `monitor`, `-h` means `--hours`, not help) | Read-only |
| `monitor top [N]` | Top N processes by memory (default 10) | Read-only |
| `monitor kill [M]` | List processes using more than M MB (default 500); asks which PIDs to end | Sends SIGTERM to the PIDs you enter, never to protected processes, security software, the shell you ran it from and its parent processes, or any other process of that shell's session (same process group or same terminal; macOS `ps` shows no session ID). If one of these checks cannot run, or the shell has no controlling terminal, nothing is signalled |
| `monitor collect` | Record one memory/CPU snapshot | Appends to `~/.mac-ops/monitor/<date>.csv`, deletes its own CSVs older than 7 days |
| `monitor setup` / `unsetup` | Install or remove the snapshot agent (every 5 minutes) | Writes or removes `~/Library/LaunchAgents/com.mac-ops.monitor.plist` and loads or unloads it |
| `status` | Health, trash and disk status, agent paths | Read-only |
| `restore <path>` | Put one item back from the trash (write a path that starts with `-` as `./-name`) | Moves it back, refuses if the original location exists |
| `restore --run <run-id>` (or `--run=<run-id>`) | Put back every item of one run that is still in the trash | Same, item by item |
| `runs [N]` | List the last N runs (default 20) | Read-only |
| `list-trash` | List the trash with expiry times | Read-only |
| `purge` | Delete expired trash items now (only items past their expiry) | **Permanently deletes** expired items |
| `purge --all` | Delete every item in the trash, expired or not. Terminal only (stdin and stdout); it prints the count, total size, oldest and newest item and deletes only after you type `yes` (anything else, or end of input, aborts with exit 1). Refused while a run holds the run lock. `--dry-run` prints the summary only. Not available through `mcp` | **Permanently deletes** every item, including refused restores and items kept past their expiry |
| `install` / `uninstall` | Enable or disable the hourly job | Writes or removes `~/Library/LaunchAgents/com.mac-ops.cleanup.plist` and loads or unloads it |
| `config` | Every setting with its effective value and source | Read-only |
| `mcp` | Read-only MCP server on stdin/stdout for MCP clients (see [MCP server](#mcp-server-claude-desktop-and-other-mcp-clients)) | What its tools run: `run-dry-run` appends to the log and holds the run lock while it runs |
| `help` (`-h`, `--help`), `version` (`-v`, `--version`) | Help text, version. Help given anywhere on the command line (`restore -h`, `status --help`) prints the help and runs nothing; two command words (`status runs`) are an error | Read-only |

Options: `--dry-run` (preview; also honoured by `restore`, `purge`, `install`, `uninstall` and `monitor setup` / `unsetup`), `--module=NAME` (run only that module, even when it is disabled), `--verbose`, `--force` (ignore the size guard), and `--scheduled` (set by launchd).

Modules: `cache`, `tmp`, `log`, `zombie`, `orphan`, `orphan-app`, `brew`, `dev`, `docker`, `browser`. Enabled by default: `cache`, `tmp`, `log` and `orphan-app`.

## Usage examples

**Before trusting a new install or a changed setting**, preview a run and read every path it would move:
```bash
mac-ops run --dry-run
```

**Run one module once**, for example after closing a large app:
```bash
mac-ops run --module=cache --dry-run
mac-ops run --module=cache
```

**See what the last runs did, and undo one** when something you needed was moved:
```bash
mac-ops runs
mac-ops restore --run 20261128T101500-12345 --dry-run
mac-ops restore --run 20261128T101500-12345
```

**Look at the trash and free its space** (only items whose 72 hours have passed are deleted):
```bash
mac-ops list-trash
mac-ops restore ~/Library/Caches/com.example.OldApp   # one item back
mac-ops purge                                          # delete expired items now
mac-ops purge --all --dry-run                          # what purge --all would delete
mac-ops purge --all                                    # delete EVERYTHING in the trash (asks for yes)
```
`purge` deletes only items whose expiry has passed; the others are deleted by the first run or `purge` after their expiry. To free that space sooner, restore what you need first, then run `purge --all`. It shows how many items it will delete, their total size and the oldest and newest item, and deletes them only when you type `yes`. That includes items that have not expired, items whose restore was refused and items kept past their expiry. It runs only in a terminal and holds the run lock while it works, so it is refused while a run is in progress. A file in the trash that the index does not list is indexed by that pass and kept, as with `purge`; running `purge --all` again deletes it. `purge --all` is not available through `mac-ops mcp`.

**Turn the hourly job on or off:**
```bash
mac-ops install
mac-ops uninstall
```

**Turn on an opt-in module, and back off.** The scheduled job reads only config.plist, so make lasting changes there:
```bash
mkdir -p ~/.mac-ops
cp "$(brew --prefix)/opt/mac-ops/libexec/config/default.plist" ~/.mac-ops/config.plist   # once
plutil -replace Modules.dev-cleanup.Enabled -bool true ~/.mac-ops/config.plist           # on
plutil -replace Modules.dev-cleanup.Enabled -bool false ~/.mac-ops/config.plist          # off
mac-ops config | grep DEV                                                                # check
```
For one manual run, the environment variable does the same: `MAC_OPS_MODULE_DEV_CLEANUP_ENABLED=true mac-ops run --dry-run`. Opt-in actions use the same steps, for example `plutil -replace Modules.orphan-app-cleanup.DataAction -string trash ~/.mac-ops/config.plist` (back to `report` to undo).

**Keep something away from mac-ops** with the ignore file:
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

**Check health after `brew upgrade mac-ops`**. When `status` reports an agent as BROKEN or STALE, re-register it:
```bash
mac-ops status
mac-ops uninstall && mac-ops install                  # cleanup agent
mac-ops monitor unsetup && mac-ops monitor setup      # monitor agent
```

**Watch memory and CPU:**
```bash
mac-ops monitor setup     # record a snapshot every 5 minutes
mac-ops monitor           # 7-day dashboard
mac-ops monitor --hours   # hourly sparklines
mac-ops monitor top 20
```

## MCP server (Claude Desktop and other MCP clients)

`mac-ops mcp` is a read-only [MCP](https://modelcontextprotocol.io) server on stdin/stdout, so an MCP client without a shell can read mac-ops state. The client starts it on demand; there is no extra LaunchAgent. Add it to the client's configuration, for Claude Desktop `~/Library/Application Support/Claude/claude_desktop_config.json`:

```json
{
  "mcpServers": {
    "mac-ops": {
      "command": "/opt/homebrew/bin/mac-ops",
      "args": ["mcp"]
    }
  }
}
```

Use the path `command -v mac-ops` prints, or `<path to the clone>/bin/mac-ops`. An `"env"` object (for example `MAC_OPS_HOME`) is passed on to every command.

| Tool | Runs | Arguments |
|---|---|---|
| `status` | `mac-ops status` | none |
| `config` | `mac-ops config` | none |
| `runs` | `mac-ops runs N` | `count`: integer 1 to 1000 (default 20) |
| `list-trash` | `mac-ops list-trash` | none |
| `run-dry-run` | `mac-ops run --dry-run` | none |

- Each tool returns the command's text output (colour codes removed) as one text item; a non-zero exit status sets `isError`.
- `run`, `purge`, `restore`, `install`, `uninstall`, `monitor` and `analyze` are not tools, and a call to them is refused as an unknown tool. Tool arguments are checked against an allowlist; nothing a client sends reaches a shell (the server starts `bin/mac-ops` with a fixed argument list).
- `run-dry-run` moves, deletes and signals nothing and writes no run manifest. Like any `run --dry-run` it creates `~/.mac-ops` and its `.trash`, `.metadata`, `.logs` and `.tmp` directories if missing, appends to `~/.mac-ops/.logs/mac-ops.log` (and rotates it past 5 MB), creates the empty lock guard file `~/.mac-ops/mac-ops.lock.guard`, and holds the run lock while it runs, so a scheduled run that starts at that moment is skipped. A preview that logs an ERROR shows the failure notification and records it in `~/.mac-ops/.notify-failure.state`, as a manual run does. `config` also creates `~/.mac-ops` if missing.
- Requirements: `/usr/bin/osascript` (JavaScript for Automation, part of macOS) runs the JSON-RPC loop (`lib/mcp/server.js`). Without it `mac-ops mcp` exits 1 with a message on stderr.
- Protocol: the `initialize` handshake of MCP 2025-11-25 (2025-06-18, 2025-03-26 and 2024-11-05 are also accepted), `tools/list`, `tools/call` and `ping`; requests are answered one at a time.

## Why mac-ops

### 72-Hour Safety Net

Every file the default modules clean is moved to `~/.mac-ops/.trash/` instead of being permanently deleted. You have **72 hours** (`TrashRetentionHours`) to restore anything with a single command. The opt-in `brew` module and Docker `prune` delete permanently; they are off by default. No other CLI cleanup tool offers this level of protection.

```bash
mac-ops restore ~/Library/Caches/com.important.app   # Undo a mistake instantly
```

### Zero Dependencies

Pure zsh. No Python, no Ruby, no Node.js. Only macOS built-in tools (`zsh`, `plutil`, `launchd`). Install and run anywhere with no setup overhead.

### 6-Layer Safety System

| Layer | Protection |
|-------|-----------|
| Whitelist | Only touches known-safe cleanup targets |
| Blacklist | System paths, keychains, and user documents are never touched |
| Size Guard | Files over 2 GB are automatically skipped |
| Process Protection | Critical system processes (`kernel_task`, `WindowServer`, `launchd`, ...) are never killed |
| User Ignore Rules | `~/.mac-ops/ignore` lets you exempt specific apps, processes, or paths |
| Lock | Prevents concurrent execution to avoid race conditions |

### 10 Cleanup Modules

Enabled by default: `cache`, `tmp`, `log`, `orphan-app`. The others are off until enabled in config.plist (see [Settings](#settings-and-configplist)).

| Module | Description |
|--------|-------------|
| `cache` | Clean `~/Library/Caches` (Apple system caches excluded; caches of installed or running apps are kept, see [Cache Protection Policy](#cache-protection-policy)) |
| `tmp` | Clean `/private/var/folders` (files you own, up to 6 levels deep, in every area of your folder: `T`, `C`, `X` and `0`) and CrashReporter. `/tmp` itself is not scanned, by decision (#89): the scan root `/tmp` is a symbolic link to `/private/tmp`, which `find` does not follow, so nothing in `/tmp` is ever moved (the log says so on every run). Scanning it would widen what mac-ops touches, `/private/tmp` also holds other users' and system files, and macOS cleans `/tmp` itself: on macOS 27 the `com.apple.tmp_cleaner` LaunchDaemon runs `/usr/libexec/tmp_cleaner` (scheduled with `StartCalendarInterval` Hour 0: in the hour after midnight, or at the next wake), which deletes files under `/tmp` whose access, modification and change times are all more than 3 days old (and empty directories not modified for more than 3 days) |
| `log` | Clean `~/Library/Logs`, system diagnostic reports; the logs of a running app are kept (folder name, or a file name up to its first `.` or `_`, matched against running apps like the cache module does), and every log is kept in a run where the running-app list cannot be read |
| `zombie` | Report zombie processes (opt-in: send SIGCHLD to eligible parents; never SIGTERM/SIGKILL) |
| `orphan` | Report orphan process candidates (sends SIGTERM only with `MAC_OPS_ORPHAN_ACTION=term`, never SIGKILL) |
| `orphan-app` | Clean residual files from deleted applications |
| `brew` | Clean Homebrew caches and outdated downloads (skipped while a running process uses an old keg) |
| `dev` | Clean Xcode DerivedData and simulator caches, npm, yarn, pnpm, pip, Gradle and CocoaPods caches; items used within 30 days are kept; `--dry-run` lists the same items a real run moves; Xcode Archives are only reported |
| `docker` | Report Docker disk usage (opt-in: prune old unused images and build cache; never containers or volumes) |
| `browser` | Clean Safari, Chrome, Firefox caches while the browser is not running; an item with anything inside modified or read within `Modules.browser-cleanup.MaxAgeDays` / `MAC_OPS_BROWSER_CACHE_MAX_AGE_DAYS` (default 30) days is kept |

### Parallel Execution

File-based modules run concurrently to minimize cleanup time. Process modules execute sequentially for safety.

### Scheduled Automation

Native `launchd` integration runs cleanup every hour, catching up on missed runs after sleep/wake. One command to install:

```bash
mac-ops install
```

## Comparison

| Feature | mac-ops | CleanMyMac | OnyX | Manual `rm` |
|---------|:-------:|:----------:|:----:|:-----------:|
| Price | Free | $39.95/yr | Free | Free |
| Safe deletion (72h recovery) | ✅ | ⚠️ | ❌ | ❌ |
| CLI support | ✅ | ❌ | ❌ | ✅ |
| Automation (launchd/cron) | ✅ | ❌ | ❌ | Manual |
| Open source | ✅ | ❌ | ❌ | N/A |
| Zero dependencies | ✅ | ❌ | ❌ | N/A |
| Process cleanup | ✅ | ❌ | ❌ | Manual |
| Disk analysis | ✅ | ✅ | ✅ | Manual |

## Trash, runs and restore in detail

`mac-ops status` starts with a health section read from the newest run manifest: last run time, its exit status, how many ERROR and WARN lines it logged, how many settings/app-data items it moved, and whether the `com.mac-ops.cleanup` and `com.mac-ops.monitor` agents are loaded (`launchctl list <label>`). When the last scheduled run failed, the cleanup agent is installed but not loaded, or it has not run for more than three intervals (`StartInterval` of the installed plist; for `StartCalendarInterval` the period of its coarsest field: Month a year, Day 31 days, Weekday a week, Hour a day, Minute an hour), the **first line** of the output is an `[ALERT] ...` line saying so. `status` is read-only.

Every run gets a run ID (`<local start time>-<pid>`, for example `20261128T101500-12345`) and a manifest at `~/.mac-ops/runs/<run-id>.json`: start and end time, exit status, ERROR/WARN counts, per-module counts, every moved path with its trash path and reason, free space (`df -k`) before and after, and `timed_out_modules`: the file modules stopped because they ran past `ParallelTimeoutSeconds` (`[]` when none; `status` shows them for the last run, and manifests from 1.5.3 and earlier, which lack the field, still read). A stopped module and its child processes get SIGTERM, then SIGKILL after `MAC_OPS_PARALLEL_KILL_GRACE_SECONDS` seconds (environment only, default 5) if any of them is still running. A run that fails or is interrupted (ERR_EXIT, INT/TERM/HUP) still writes its manifest with its exit status. The newest 200 manifests are kept (independent of log rotation); `--dry-run` writes none. Each trash index record of a run carries its `run_id`. `mac-ops restore --run <run-id>` restores every item of that run that is still in the trash, one by one through the single-item restore: an item whose original location exists again is refused and left alone, items already restored or purged are reported as no longer in the trash, an item whose index record is damaged (ignored, with a WARN) is named and counted as held by an ignored index record instead (restore it by path), and the command exits non-zero if anything was refused or failed. It honours `--dry-run`.

The cleaned-item count (run report, notification, `cleaned_items` and the per-module counts of the manifest) counts **items moved to the mac-ops trash**: one per path handed to the trash, whatever it holds. A cache directory with 500 files is one item, a log file is one item, a dev cache entry (an npm `_cacache` sub-folder, a DerivedData project folder) is one item. In `--dry-run` the count is the number of items a real run would move. The modules that do not move to the trash count differently: `brew` counts the `Removing:` lines of `brew cleanup` (permanent deletion), Docker `prune` adds 1 per prune run (permanent deletion, nothing is moved), and `zombie` and `orphan` count the processes they actually signal in a separate figure (the processes figure: `killed_processes` in the manifest). That figure is 0 in `--dry-run` and in report mode, because no signal is sent (a dry-run also skips the re-check made right before a signal, so it cannot tell how many a real run would send); the orphan dry-run log line says how many candidates would be sent SIGTERM.

`mac-ops status` shows two trash figures: the indexed total (moved to trash, **pending purge** - that space is not reclaimed until the items are purged) and what the trash directory really occupies on disk. `mac-ops purge` logs the measured change in free space (`df`) next to the indexed size, because a `du` figure is not always reclaimable space (APFS clones share blocks).

In the first real purge pass (a run or `mac-ops purge`) of a different mac-ops version - after an upgrade or a downgrade, or the first one ever while the trash holds items - anything that would be purged is kept for 24 more hours instead, so an upgrade is never the moment something disappears. Each item is postponed this way at most once (it is marked `"version_postponed"` in the index); an item already postponed once is purged when due, whatever version runs. When the pass postpones at least one item, it logs one WARN and sends one notification (scheduled runs) naming the old and new version, how many trash items there are, how many expire within 24 hours and the earliest expiry. mac-ops 1.5.1 and earlier record no version, so the first purge after upgrading from them counts as a version change and the notice names the old version as "an unknown earlier version". The version is recorded in `~/.mac-ops/.trash-version.state` and shown by `status`; `--dry-run` reports the notice and records nothing.

Expiry is wall-clock time, so a Mac that was off or asleep for days, or a clock that jumps forward, makes many items due at once. When a real purge pass finds that the previous one ran more than 48 hours ago (recorded in `~/.mac-ops/.trash-purge.state`) and more than half of all trash items are due, the due items are kept 24 more hours instead, with one WARN. Each item is postponed this way at most once (`"gap_postponed"` in the index), so this never purges anything earlier, only up to 24 hours later. Without a recorded time (the first pass after an upgrade), with a time in the future, or when the postponement cannot be saved, items are purged when due as before. `--dry-run` reports it and records nothing.

Before every purge the trash is reconciled with its index. An item that is on disk but missing from the index is re-indexed with the **current** time as its trashed time, so it gets the full 72 hours from the moment it is found; it is marked `"source": "reconcile"` in the index (its change time is kept as `original_time`, for information only) and it is never deleted in the purge pass that found it. Each re-indexed item is logged with its path, size, original time and new expiry. Leftover `.index.json.tmp.*` files (older than one hour, from an interrupted index write) are first searched for entries the index lost: an entry still on disk keeps its recorded trashed time only if that leaves at least 24 hours before it expires, otherwise it is stamped now. The processed files are then moved to `.index-recovery/` inside the trash and are never deleted. Nothing unindexed is deleted on sight.

An index record whose trash path is not a canonical path inside the trash (a damaged or hand-edited index) is ignored: it is never purged, restored or listed, and its file, if it is in the trash, is re-indexed like any unindexed item. It is logged once with a WARN (the keys already reported are kept in `~/.mac-ops/.trash-quarantine.state`, written only by a real run or purge and removed when no record is ignored any more), and `status` shows how many records are ignored until the index is fixed by hand.

`--dry-run` changes nothing on disk for `purge`, `restore`, `install`, `uninstall` and `monitor setup` / `unsetup`: no deletion, no index write, no plist migration, no lock file, no `lsof` cache. Every skipped action is logged as `[DRY_RUN] Will ...`. `list-trash` and `status` never write (they do not migrate legacy metadata or create a missing index). The index is serialized with an fcntl lock (`zsh/system` `zsystem flock` on `.index.flock`), which the kernel releases when its owner exits, so a live owner can never lose it to another process.

Moves into the trash are all-or-nothing: a same-volume move is a single atomic rename; if a rename is not possible the copy is verified (entry count and total size) before the source is removed, and on any failure the source stays untouched and the partial copy is removed. Right before the source is removed it is checked again; if it changed after the copy, the source is kept and the trashed copy is removed. If the source then cannot be removed (its folder is not writable, for example) and what is left is byte-identical to the trashed copy, the copy is removed again and the item is reported as not moved. Otherwise the copy stays in the trash, restorable, with a WARN saying whether the source was partly removed or changed during the move; neither case is counted as moved. If the comparison cannot run, the copy is kept and reported as moved, as before. A file, or a directory with anything inside it, that a running process has open is not moved (for example a sqlite database in use). If that cannot be determined because `lsof` is missing or fails, or because the cached list cannot be written to `~/.mac-ops/.tmp`, nothing is moved and the error names which of the two it was. The check uses one cached `lsof` list per run; set `MAC_OPS_TRASH_SKIP_OPEN_DIRS=false` to disable it.

## Configuration

### Settings and config.plist

Every setting can be set three ways. The first one found wins:

1. an environment variable (`MAC_OPS_...`)
2. `~/.mac-ops/config.plist` (or the file named by `MAC_OPS_CONFIG_FILE`), using the key path below
3. the built-in default

Command-line flags (`--dry-run`, `--verbose`, `--force`) override all three, so `--dry-run` holds even when config.plist says `DryRun` is false.
The scheduled launchd job passes no `MAC_OPS_*` variables, so use config.plist for settings that should apply to scheduled runs.
Start from [`config/default.plist`](config/default.plist), which lists every key with its default: `cp config/default.plist ~/.mac-ops/config.plist`.

- A missing key, or no config file, means the default.
- A config file that cannot be parsed stops every command with an error (on stderr and in the log); mac-ops never runs on defaults you did not choose.
- A value of the wrong type (not an integer, below the minimum, not an allowed word) logs a WARN and uses the default.
- `Modules.<name>.Enabled` accepts only `<true/>` / `<false/>` (or the exact strings `true` / `false`; the same for `MAC_OPS_MODULE_<NAME>_ENABLED`). `yes`, `1` or `TRUE` never enable a module: they log a WARN and keep the default. An inexact off value (`no`, `0`, `FALSE`, `off`) logs a WARN and disables the module.
- `mac-ops config` prints every setting with its effective value and its source (`env`, `file`, `default` or `cli`).

Modules: a plain `mac-ops run` runs only enabled modules and logs one line for each disabled one. By default only modules that move files to the mac-ops trash are enabled (`cache`, `tmp`, `log`, `orphan-app`). `brew` (deletes permanently), `dev`, `browser`, `docker`, `zombie` and `orphan` (process modules) are off until you enable them. `mac-ops run --module=NAME` runs that one module even when it is disabled, and logs that it was explicitly requested.

| config.plist key | Environment variable | Default | Allowed |
|---|---|---|---|
| `DryRun` | `MAC_OPS_DRY_RUN` | `false` | true / false |
| `Verbose` | `MAC_OPS_VERBOSE` | `false` | true / false |
| `Force` | `MAC_OPS_FORCE` | `false` | true / false |
| `TrashRetentionHours` | `MAC_OPS_TRASH_RETENTION_HOURS` | `72` | integer 1 to 8760 (one year) |
| `MaxSingleFileBytes` | `MAC_OPS_MAX_SINGLE_FILE_BYTES` | `2147483648` | integer >= 1 |
| `ParallelTimeoutSeconds` | `MAC_OPS_PARALLEL_TIMEOUT_SECONDS` | `300` | integer >= 1 |
| `IndexLockTimeoutSeconds` | `MAC_OPS_INDEX_LOCK_TIMEOUT_SECONDS` | `120` | integer >= 1 |
| `OpenFilesTTLSeconds` | `MAC_OPS_OPEN_FILES_TTL_SECONDS` | `60` | integer >= 0 |
| `TrashSkipOpenDirs` | `MAC_OPS_TRASH_SKIP_OPEN_DIRS` | `true` | true / false |
| `TrashReconcileMaxDepth` | `MAC_OPS_TRASH_RECONCILE_MAX_DEPTH` | `6` | integer >= 1 |
| `TrashRecoveryMinLeftHours` | `MAC_OPS_TRASH_RECOVERY_MIN_LEFT_HOURS` | `24` | integer >= 0 |
| `Modules.cache-cleanup.Enabled` | `MAC_OPS_MODULE_CACHE_CLEANUP_ENABLED` | `true` | true / false |
| `Modules.cache-cleanup.MaxAgeDays` | `MAC_OPS_CACHE_MAX_AGE_DAYS` | `30` | integer >= 1 |
| `Modules.cache-cleanup.RecentDays` | `MAC_OPS_CACHE_RECENT_DAYS` | `7` | integer >= 0 |
| `Modules.tmp-cleanup.Enabled` | `MAC_OPS_MODULE_TMP_CLEANUP_ENABLED` | `true` | true / false |
| `Modules.tmp-cleanup.MaxAgeDays` | `MAC_OPS_TMP_MAX_AGE_DAYS` | `3` | integer >= 1 (the threshold of the `/tmp` scan only; `/tmp` is not scanned by decision, see the `tmp` module, so on a Mac this setting has no effect. It is still validated and shown by `mac-ops config`, and it does not change `/private/var/folders` or CrashReporter, which use the next two settings) |
| `Modules.tmp-cleanup.VarFoldersMaxAgeDays` | `MAC_OPS_VAR_FOLDERS_MAX_AGE_DAYS` | `7` | integer >= 1 (selected with `find -mtime +N`; measured on macOS 27, `/usr/bin/find` takes files more than N+1 days old, so about one day later than the value) |
| `Modules.tmp-cleanup.CrashMaxAgeDays` | `MAC_OPS_CRASH_MAX_AGE_DAYS` | `14` | integer >= 1 (same `find -mtime +N` rule: more than N+1 days) |
| `Modules.log-cleanup.Enabled` | `MAC_OPS_MODULE_LOG_CLEANUP_ENABLED` | `true` | true / false |
| `Modules.log-cleanup.MaxAgeDays` | `MAC_OPS_LOG_CLEANUP_MAX_AGE_DAYS` | `7` | integer >= 1 |
| `Modules.log-cleanup.DiagReportMaxAgeDays` | `MAC_OPS_DIAG_REPORT_MAX_AGE_DAYS` | `30` | integer >= 1 |
| `Modules.orphan-app-cleanup.Enabled` | `MAC_OPS_MODULE_ORPHAN_APP_CLEANUP_ENABLED` | `true` | true / false |
| `Modules.orphan-app-cleanup.GraceDays` | `MAC_OPS_ORPHAN_APP_GRACE_DAYS` | `7` | integer >= 0 |
| `Modules.orphan-app-cleanup.DataAction` | `MAC_OPS_ORPHAN_APP_DATA_ACTION` | `report` | report / trash |
| `Modules.brew-cleanup.Enabled` | `MAC_OPS_MODULE_BREW_CLEANUP_ENABLED` | `false` | true / false |
| `Modules.dev-cleanup.Enabled` | `MAC_OPS_MODULE_DEV_CLEANUP_ENABLED` | `false` | true / false |
| `Modules.dev-cleanup.MaxAgeDays` | `MAC_OPS_DEV_CACHE_MAX_AGE_DAYS` | `30` | integer >= 1 |
| `Modules.browser-cleanup.Enabled` | `MAC_OPS_MODULE_BROWSER_CLEANUP_ENABLED` | `false` | true / false |
| `Modules.browser-cleanup.MaxAgeDays` | `MAC_OPS_BROWSER_CACHE_MAX_AGE_DAYS` | `30` | integer >= 1 |
| `Modules.docker-cleanup.Enabled` | `MAC_OPS_MODULE_DOCKER_CLEANUP_ENABLED` | `false` | true / false |
| `Modules.docker-cleanup.Action` | `MAC_OPS_DOCKER_ACTION` | `report` | report / prune |
| `Modules.docker-cleanup.PruneUntilHours` | `MAC_OPS_DOCKER_PRUNE_UNTIL_HOURS` | `720` | integer >= 1 |
| `Modules.docker-cleanup.ProbeTimeoutSeconds` | `MAC_OPS_DOCKER_PROBE_TIMEOUT` | `10` | integer >= 1 |
| `Modules.zombie-killer.Enabled` | `MAC_OPS_MODULE_ZOMBIE_KILLER_ENABLED` | `false` | true / false |
| `Modules.zombie-killer.Action` | `MAC_OPS_ZOMBIE_ACTION` | `report` | report / sigchld |
| `Modules.orphan-killer.Enabled` | `MAC_OPS_MODULE_ORPHAN_KILLER_ENABLED` | `false` | true / false |
| `Modules.orphan-killer.MinRunningHours` | `MAC_OPS_ORPHAN_MIN_RUNNING_HOURS` | `24` | integer >= 1 |
| `Modules.orphan-killer.Action` | `MAC_OPS_ORPHAN_ACTION` | `report` | report / term |
| `Monitor.RetentionDays` | `MAC_OPS_MONITOR_RETENTION_DAYS` | `7` | integer >= 1 |
| `Monitor.KillThresholdMB` | `MAC_OPS_MONITOR_KILL_THRESHOLD_MB` | `500` | integer >= 1 |
| `Notify.OnSuccess` | `MAC_OPS_NOTIFY_ON_SUCCESS` | `false` | true / false |
| `Notify.FailureRepeatHours` | `MAC_OPS_NOTIFY_REPEAT_HOURS` | `24` | integer 1 to 8760 |

Age settings: the file modules measure age in three different ways, and by decision they are not unified (#89), because moving any of them to another's rule would move some items earlier than today. `cache` (`MaxAgeDays`, `RecentDays`), `log` and the diagnostic reports move an item from exactly N days (`now - mtime >= N * 86400`). `tmp` (`VarFoldersMaxAgeDays`, `CrashMaxAgeDays`) uses `find -mtime +N`, which takes files more than N+1 days old. `dev`, `browser` and the in-use check of `tmp` keep an item while anything inside it was modified or read after "N calendar days ago". The details are in `lib/modules/tmp-cleanup.zsh`.

Notifications: a failed run (an ERROR logged or a non-zero exit) shows a macOS notification, scheduled or manual. The same failure (same exit status and the same ERROR messages, with run IDs and timestamps left out) is notified at most once per `Notify.FailureRepeatHours` (default 24); a different failure is notified at once. The last 8 distinct failures are remembered, so two failures that alternate are each notified once per interval. The error and warning counts (notification and run manifest) are this run's own ERROR and WARN lines, parallel modules included; lines other processes write to the same log are not counted. A successful scheduled run is notified only when `Notify.OnSuccess` is true. An item larger than `MaxSingleFileBytes` is skipped with a WARN naming the limit; it does not make the run fail. A module that returns non-zero logs one WARN (`Module <name> failed (exit status N)`, counted with the warnings); the other modules still run and the run's exit status is unchanged.

### Environment Variables

You can customize cleanup behavior by setting environment variables:

```bash
# Cache cleanup settings
export MAC_OPS_CACHE_MAX_AGE_DAYS=30   # Move caches older than N days to the trash (default: 30)
export MAC_OPS_CACHE_RECENT_DAYS=7     # Protect caches used within N days (default: 7)

# Browser cache settings (module off by default)
export MAC_OPS_BROWSER_CACHE_MAX_AGE_DAYS=30  # Keep items used (modified or read) within N days (whole number >= 1, default: 30)

# Orphan process settings
export MAC_OPS_ORPHAN_ACTION=report          # report (default): list candidates only, term: send SIGTERM to candidates
export MAC_OPS_ORPHAN_MIN_RUNNING_HOURS=24   # Only consider processes running N hours or more (whole number >= 1, default: 24)

# Example: More aggressive cache cleanup
MAC_OPS_CACHE_MAX_AGE_DAYS=14 mac-ops run --module=cache

# Example: Protect only very recent caches
MAC_OPS_CACHE_RECENT_DAYS=1 mac-ops run --module=cache

# Orphan app data settings
export MAC_OPS_ORPHAN_APP_GRACE_DAYS=7          # Skip entries modified (or holding a file modified) within N days (default: 7)
export MAC_OPS_ORPHAN_APP_DATA_ACTION=report    # Orphans in settings/data locations: report (default) or trash
# Settings/data locations: Application Support, Preferences, Containers, HTTPStorages (cookies),
# WebKit (per-app local storage, IndexedDB).
# Only the exact value "trash" moves them; any other value reports.
# An entry is never touched when an installed app (or a helper/login item nested inside one)
# has the same bundle ID vendor, e.g. com.garmin.*, or when it is a symbolic link.

# Example: Preview what opting in to moving orphan settings/data would do
MAC_OPS_ORPHAN_APP_DATA_ACTION=trash mac-ops run --module=orphan-app --dry-run
```

### Orphan Processes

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

### Ignore File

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

### Cache Protection Policy

The cache cleanup module includes **smart protection** to prevent accidental deletion of active application data:

1. ✅ **Apple system caches** (`com.apple.*`) - Always protected
2. ✅ **Installed applications** - Caches of installed apps are protected. "Installed" is the same set the orphan-app module uses (`/Applications`, `~/Applications`, `/System/Applications`, Spotlight, Homebrew Caskroom, launchd labels, and helpers/login items nested inside apps) plus every `*.app` (symbolic links included) in `/Applications` and `~/Applications`. A cache folder is protected when its name is an installed bundle ID, a sub-identifier of one (`com.example.app.helper`) or has the same vendor (`com.example.*`), compared case-insensitively
3. ✅ **Running applications** - Caches of running apps are protected, with the check the tmp module uses: bundle ID, sub-identifier, vendor or app name (`Telegram`), case-insensitive; nothing is moved when the running-app list cannot be read
4. ✅ **Recently used caches** - Caches accessed within `MAC_OPS_CACHE_RECENT_DAYS` (default: 7 days) are protected
5. ✅ **Orphan caches only** - Only caches from uninstalled/inactive apps older than `MAC_OPS_CACHE_MAX_AGE_DAYS` (default: 30 days) are cleaned

This ensures your login sessions, preferences, and active app data are never touched during cleanup.

## Scheduled Execution

### Method 1: launchd (Recommended)

macOS native scheduler runs automatically every hour. Catches up on missed tasks when waking from sleep.

```bash
# Install
mac-ops install
```

```bash
# Uninstall
mac-ops uninstall
```

`install` and `monitor setup` write the new plist beside the installed one and rename it into place. If launchctl does not load the new plist, it is not left in `~/Library/LaunchAgents`: the previous plist is put back and loaded again, or on a first install the new plist is removed, and the command exits non-zero.

With a Homebrew install the agent is registered with the version-independent `$(brew --prefix)/opt/mac-ops/libexec/bin/mac-ops` path, so it keeps working after `brew upgrade mac-ops`. `mac-ops status` reports an installed plist whose program path does not exist, is a directory or is not executable (BROKEN, with which of the three in the message) or is a versioned `Cellar/mac-ops/<version>` path that the next upgrade deletes (STALE), together with the exact command that fixes it: `mac-ops monitor unsetup && mac-ops monitor setup` for the monitor agent, `mac-ops uninstall && mac-ops install` for the cleanup agent.

The agents' launchd logs go to `$MAC_OPS_HOME/.logs` (default `~/.mac-ops/.logs`): `launchd-stdout.log` / `launchd-stderr.log` (cleanup) and `monitor-stdout.log` / `monitor-stderr.log` (monitor). A scheduled run and `monitor collect` rename their agent's log to `<name>.1` once it is larger than 5 MB (one previous file is kept); launchd starts a new file at the next run. When `MAC_OPS_HOME` is set to another absolute path at install time, it is also written into the plist's `EnvironmentVariables`, so the scheduled runs use that home too.

### Removing mac-ops

`mac-ops uninstall` removes only the hourly cleanup agent. The monitor agent is separate, so remove both before removing the package; otherwise launchd keeps starting a program that no longer exists:

```bash
mac-ops list-trash          # restore anything you still need first
mac-ops uninstall           # cleanup agent (com.mac-ops.cleanup)
mac-ops monitor unsetup     # monitor agent (com.mac-ops.monitor), if you set it up
brew uninstall mac-ops
```

From a source checkout, `./uninstall.sh` does both agent steps (through `mac-ops uninstall` and `mac-ops monitor unsetup`) and removes crontab lines containing `mac-ops`; both steps run with dry run off, whatever `DryRun` or `MAC_OPS_DRY_RUN` say, and it exits non-zero and names what was not removed if `bin/mac-ops` is missing, a step fails or an agent's plist is still there afterwards. `mac-ops uninstall` and `mac-ops monitor unsetup` themselves fail, keep the plist and say so when the agent is still loaded after `launchctl unload`, so that the removal can be retried. Otherwise remove any crontab lines you added yourself (`crontab -e`). `~/.mac-ops` (trash, logs, run manifests, config) is kept; delete it by hand only when nothing in the trash is needed.

### Method 2: crontab

```bash
crontab -e
```

Add the following content:

```cron
# Run mac-ops every hour (cron's PATH has no Homebrew directory: use the full path, see `command -v mac-ops`)
0 * * * * /opt/homebrew/bin/mac-ops run --scheduled >> ~/.mac-ops/.logs/cron.log 2>&1

# Or run daily at 3 AM
0 3 * * * /opt/homebrew/bin/mac-ops run --scheduled >> ~/.mac-ops/.logs/cron.log 2>&1
```

### Method 3: Monitor Collection (launchd)

Automatically collect CPU/memory snapshots every 5 minutes:

```bash
mac-ops monitor setup    # Install launchd agent
mac-ops monitor unsetup  # Uninstall
```

Or via crontab:

```cron
*/5 * * * * /opt/homebrew/bin/mac-ops monitor collect >> ~/.mac-ops/.logs/monitor.log 2>&1
```

## Cautions

### Destructive Commands

> **WARNING**: The following commands are irreversible. Data cannot be recovered once executed.

```bash
# 1. Force cleanup - bypasses the size guard (2GB limit)
mac-ops run --force

# 2. Permanently delete all trash - bypasses 72-hour grace period (asks for yes)
mac-ops purge --all
```

| Command | Risk | What It Does |
|---------|------|--------------|
| `run --force` | **HIGH** | Skips the size guard, so files over 2GB are cleaned too |
| `purge --all` | **CRITICAL** | Permanently deletes every recoverable file in the trash, bypassing the 72-hour safety net (after a summary and a typed `yes`) |

**Before running these commands:**
1. Run `mac-ops list-trash` to check what is in the trash
2. Run `mac-ops run --dry-run` to preview cleanup targets
3. Restore any important files with `mac-ops restore <path>`

### Full Disk Access Permission Required

Due to macOS TCC policy, **Full Disk Access** permission is required to access certain paths like `~/Library/Caches`, `~/Library/Logs`.

```
System Settings > Privacy & Security > Full Disk Access
```

Add Terminal.app (or iTerm, Warp, etc. depending on your terminal). For launchd automatic execution, add the program the agent runs (the path `mac-ops install` prints, also shown by `mac-ops status`). `mac-ops` is a zsh script, so the program macOS starts for it is `/bin/zsh`, and macOS may attribute its file access to that interpreter: if adding the script is not enough, add `/bin/zsh` as well. Granting `/bin/zsh` gives Full Disk Access to every zsh script, so add it only if the script alone is not enough.

### Run dry-run First

When using for the first time, always check what files will be cleaned with `--dry-run`.

```bash
mac-ops run --dry-run
```

### 72-hour Grace Period

- Items the default modules clean are moved to `~/.mac-ops/.trash/` and purged **after 72 hours** (`TrashRetentionHours`) by the next run or `mac-ops purge`
- You can restore with `mac-ops restore <path>`, or a whole run with `mac-ops restore --run <run-id>`, until then
- Running `mac-ops purge` immediately purges expired items; `mac-ops purge --all` deletes every item after you type `yes`

### Paths Never Touched

| Path | Reason |
|------|--------|
| `/System/*`, `/bin/*`, `/sbin/*`, `/usr/*` | SIP protected |
| `~/Library/Keychains/*` | Keychains (passwords, certificates) |
| `~/Library/Preferences/*` | User preferences. Exception: orphan-app may move the plist of an app that is no longer installed, only with `Modules.orphan-app-cleanup.DataAction` = `trash` (default `report`: listed, never moved) |
| `~/Documents/*`, `~/Desktop/*`, `~/Downloads/*` | User documents |
| `/Library/LaunchDaemons/*`, `/Library/LaunchAgents/*` | System services |

### Processes Never Killed

```
kernel_task, launchd, WindowServer, loginwindow,
SystemUIServer, Finder, Dock, cfprefsd, mds, mds_stores,
coreaudiod, opendirectoryd, diskarbitrationd, configd,
UserEventAgent, trustd, securityd, syslogd, notifyd, logd, powerd
```

### Docker Module

Report-only by default: logs `docker system df`, the number of stopped containers, unused images older than the age limit and the reclaimable build cache. Stopped containers and volumes are never removed (they can hold data, and Docker deletes permanently). Skipped when Docker is not installed or the daemon does not answer `docker info` within `MAC_OPS_DOCKER_PROBE_TIMEOUT` seconds (default 10); Docker Desktop is never started or quit.

The age limit is the image's **creation (build) date**, not the date it was pulled: Docker's `until=<N>h` filter matches on `Created`. With `Action=prune`, an unused image that was built long ago but pulled today is removed on the next run, and you need to pull or build it again. Build cache entries are filtered by their own creation time the same way.

```bash
export MAC_OPS_DOCKER_ACTION=report             # report (default) or prune; only the exact value "prune" acts
export MAC_OPS_DOCKER_PRUNE_UNTIL_HOURS=720     # prune: only images/build cache created more than N hours ago (default 720 = 30 days)
# "created" is the image's build date, not the pull date: an old image pulled today is pruned too
# prune runs exactly: docker image prune -a --filter "until=<N>h" -f
#                     docker builder prune --filter "until=<N>h" -f
```

### Zombie Module

Report-only by default: each zombie is logged with its PID, parent PID, parent executable and age. A zombie holds no resources, so its parent is never terminated. `MAC_OPS_ZOMBIE_ACTION=sigchld` (exact value) sends SIGCHLD to the parent, never to PID 1, to an ancestor of the mac-ops run, to protected or ignored processes, or to security software. Each SIGCHLD actually sent is counted in the run's processes figure (summary, notification, `killed_processes` in the run manifest); dry-run and report mode count none.

### Size Guard

An item larger than `MaxSingleFileBytes` (default 2 GB) is skipped with a WARN. Can be overridden with `--force`.

## Project Structure

```
mac-ops/
├── bin/mac-ops                    # CLI entry point
├── lib/
│   ├── core/                      # Core utilities
│   │   ├── config.zsh             # Settings registry and config.plist loader
│   │   ├── dispatch.zsh           # Module selection (Enabled flags) and dispatch
│   │   ├── run.zsh                # Run ID, run manifests, runs/status health, restore --run
│   │   ├── schedule.zsh           # launchd agents: install, remove, state
│   │   ├── trash.zsh              # Trash management
│   │   ├── logger.zsh             # Logging
│   │   ├── lock.zsh               # Prevent duplicate execution
│   │   ├── safety.zsh             # Safety system
│   │   ├── disk.zsh               # Disk monitoring
│   │   └── ignore.zsh             # User ignore rules (~/.mac-ops/ignore)
│   ├── modules/                   # Cleanup modules
│   │   ├── cache-cleanup.zsh
│   │   ├── tmp-cleanup.zsh
│   │   ├── log-cleanup.zsh
│   │   ├── zombie-killer.zsh
│   │   ├── orphan-killer.zsh
│   │   ├── orphan-app-cleanup.zsh
│   │   ├── brew-cleanup.zsh
│   │   ├── dev-cleanup.zsh
│   │   ├── docker-cleanup.zsh
│   │   ├── browser-cleanup.zsh
│   │   ├── analyze.zsh
│   │   └── monitor.zsh
│   └── utils/                     # Shared utilities
│       ├── format.zsh             # Size formatting, colors, run report
│       ├── json.zsh               # JSON line helpers (trash index, run manifests), ISO 8601 times
│       ├── notify.zsh             # macOS notifications
│       ├── parallel.zsh           # Wait for parallel modules with a timeout
│       ├── running.zsh            # Running process / running app detection
│       ├── security-keywords.zsh  # Security software keywords (never touched)
│       └── snapshot.zsh           # Disk/memory snapshot before and after a run
├── config/                        # Configuration files
│   ├── default.plist              # Every setting with its default (copy to ~/.mac-ops/config.plist)
│   └── ignore.example             # Example ignore file template
├── launchd/                       # launchd agents
├── scripts/                       # Utility scripts
├── demo/                          # Demo and example files
├── .github/                       # GitHub workflows and templates
└── tests/                         # Test suites
    ├── test-trash.zsh             # Trash, index, restore and purge
    ├── test-safety.zsh            # Protected paths and processes, size guard
    ├── test-core-safety.zsh       # Config loading, CLI precedence, module flags, settings
    ├── test-modules.zsh           # Module behaviour
    ├── test-module-safety.zsh     # docker, zombie, dev, cache, orphan-app, brew safety
    ├── test-file-cleanup.zsh      # tmp, log, cache, browser, dev protection
    ├── test-orphan-killer.zsh     # Orphan process candidate rules
    ├── test-timeout.zsh           # Parallel module timeout
    ├── test-e2e.zsh               # End-to-end CLI runs
    ├── test-characterization-*.zsh # What each module selects, refuses and counts (#61)
    └── test-fixes-*.zsh           # Regression tests of follow-up fixes (#68, #60)
```

## Related

[mac-optimize](https://github.com/seunggabi/mac-optimize) is a Claude Code skill for the other half of the job. mac-ops does unattended hourly maintenance with safe defaults and a 72-hour trash. The skill does an interactive one-off pass: it diagnoses memory, CPU, disk, services and auto-start items, asks you about anything that needs a decision (services, Docker, old build output, unused apps), and reports before/after numbers with a 100-point score. Start it with `/mac-optimize`, optionally followed by `disk`, `memory`, `brew`, `services`, `security`, `health`, `score`, `report` / `dry-run` (diagnose and report, change nothing) or `help`. It keeps the list of what it moved and the rebuild recipes in `~/.mac-optimize/rebuild/<YYYYMMDD>/`. When mac-ops is installed, the skill reads `mac-ops version`, `status`, `config`, `runs` and `list-trash`, and previews the next run with `mac-ops run --dry-run`. It runs a mac-ops command that changes something (`run`, `purge`, `restore`, `install`, `uninstall`, `monitor kill`, `monitor setup` / `unsetup`) only when you pick it, and uses `mac-ops restore --run` to undo a run you pick only after comparing the trashed copy with the live one. When mac-ops is not installed, it recommends mac-ops if the caches and logs it cleaned will grow back and no other scheduled cleaner is active.

```bash
npx -y skills add seunggabi/mac-optimize -g -a claude-code -y
```

## Contributing

Contributions are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines on how to submit issues, feature requests, and pull requests.

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=seunggabi/mac-ops&type=Date)](https://star-history.com/#seunggabi/mac-ops&Date)

## License

[MIT](LICENSE)

<!-- GitHub Topics: macos, cli, cleanup, disk-space, system-optimization, shell, productivity, macos-utility, zsh -->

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

Read the preview before step 3. Full Disk Access is optional: without it, folders macOS protects are skipped (see [Full Disk Access](#full-disk-access-optional)).

When `mac-ops install` succeeds in a terminal, it asks once, default no, whether to star the repo on GitHub. Only an answer starting with `y` stars it (through your signed-in `gh`); users who already starred are not asked. If `gh` is missing or not signed in, it prints the repo link instead. It never asks again (marker `~/.mac-ops/star-offered`), and `MAC_OPS_NO_STAR=1` turns it off.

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
| `analyze` | Disk space report of the cleanup targets, plus downloaded Aerial videos (removed in System Settings, not counted as reclaimable), and JetBrains rollback copies (`Toolbox/backup`, older IDE cache folders; kept by mac-ops, not counted again) | Read-only |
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

**Change settings, keep paths away from mac-ops, re-register the agents after an upgrade:** see [Configuration](docs/configuration.md#example-turn-on-an-opt-in-module-and-back-off), the [ignore file](docs/cleanup-rules.md#ignore-file) and [Scheduled execution](docs/scheduling.md#re-registering-the-agents-after-an-upgrade).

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

Every file the default modules clean is moved to `~/.mac-ops/.trash/` instead of being permanently deleted. You have **72 hours** (`TrashRetentionHours`) to restore anything with a single command. The opt-in `brew` module and Docker `prune` delete permanently; they are off by default. Of the open-source CLI cleaners in the [comparison](#comparison), Mole's `mo clean` and mac-cleanup-py delete what they clean permanently.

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

Enabled by default: `cache`, `tmp`, `log`, `orphan-app`. The others are off until enabled in config.plist (see [Settings](docs/configuration.md#settings-and-configplist)).

| Module | Description |
|--------|-------------|
| `cache` | Clean `~/Library/Caches` (Apple system caches excluded; caches of installed or running apps are kept, see [Cache Protection Policy](docs/cleanup-rules.md#cache-protection-policy)); JetBrains caches are kept except the Toolbox installer DMGs in `JetBrains/Toolbox/download`, which move after 7 days |
| `tmp` | Clean `/private/var/folders` (files you own, up to 6 levels deep, in every area of your folder: `T`, `C`, `X` and `0`) and CrashReporter. `/tmp` itself is not scanned, by decision (#89): the scan root `/tmp` is a symbolic link to `/private/tmp`, which `find` does not follow, so nothing in `/tmp` is ever moved (the log says so on every run). Scanning it would widen what mac-ops touches, `/private/tmp` also holds other users' and system files, and macOS cleans `/tmp` itself: on macOS 27 the `com.apple.tmp_cleaner` LaunchDaemon runs `/usr/libexec/tmp_cleaner` (scheduled with `StartCalendarInterval` Hour 0: in the hour after midnight, or at the next wake), which deletes files under `/tmp` whose access, modification and change times are all more than 3 days old (and empty directories not modified for more than 3 days) |
| `log` | Clean `~/Library/Logs`, system diagnostic reports; the logs of a running app are kept (folder name, or a file name up to its first `.` or `_`, matched against running apps like the cache module does), and every log is kept in a run where the running-app list cannot be read |
| `zombie` | Report zombie processes (opt-in: send SIGCHLD to eligible parents; never SIGTERM/SIGKILL) |
| `orphan` | Report orphan process candidates (sends SIGTERM only with `MAC_OPS_ORPHAN_ACTION=term`, never SIGKILL) |
| `orphan-app` | Clean residual files from deleted applications |
| `brew` | Clean Homebrew caches and outdated downloads (skipped while a running process uses an old keg) |
| `dev` | Clean Xcode DerivedData and simulator caches, npm, yarn, pnpm, pip, Gradle and CocoaPods caches; items used within 30 days are kept; `--dry-run` lists the same items a real run moves; Xcode Archives and pre-commit and tool virtualenvs whose interpreter is gone (`repo*/py_env-*` under `$PRE_COMMIT_HOME`, default `~/.cache/pre-commit`; pipx, poetry, pyenv-virtualenv, virtualenvwrapper, uv tool and hatch venvs under their default or environment-set roots) are only reported |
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

Each cell says what the project's own repository or website states. "Not documented" means the linked source does not mention it, not that the feature cannot exist. Checked on 2026-11-29 against Mole at [`c6f5d7e`](https://github.com/tw93/Mole/tree/c6f5d7eb4cff039044c2c30a5b2ff42f78dba13e), mac-cleanup-py at [`c8fbdb4`](https://github.com/mac-cleanup/mac-cleanup-py/tree/c8fbdb402dc04cb4e4893b6f752a827470a071b0), and the CleanMyMac and OnyX pages linked below.

| | mac-ops | [Mole](https://github.com/tw93/Mole) (CLI `mo`) | [mac-cleanup-py](https://github.com/mac-cleanup/mac-cleanup-py) | [CleanMyMac](https://macpaw.com/cleanmymac) | [OnyX](https://www.titanium-software.fr/en/onyx.html) | Sources |
|---|---|---|---|---|---|---|
| What it cleans goes to a trash you can restore from | Yes: its own trash for 72 hours, `mac-ops restore <path>` | `clean`, `purge` and `installer` delete permanently. `uninstall`, `analyze` and `slim` move items to the macOS Trash | No: `-n` is "Run without deleting stuff" | Not documented | Not documented | [m1], [c1], [s3], [o1] |
| Undo everything one run did | Yes: `mac-ops restore --run <run-id>` | Not documented (`mo history` lists past operations) | Not documented | Not documented | Not documented | [m1], [c1], [s3], [o1] |
| Runs unattended on a schedule | Yes: hourly launchd job (`mac-ops install`) | No scheduler documented. Its AGENTS.md says not to add schedulers or background agents to the CLI | Not documented | Not documented: reminders to scan, set on the Notifications tab | Not documented | [m2], [c1], [s2] |
| Risky actions only report until you opt in | Yes: settings/data of removed apps and the `docker`, `zombie` and `orphan` modules report by default | Preview with `--dry-run`. Asks for confirmation when an action needs it | Preview with `-n`; `-f` accepts all warnings | You review the scan results and click Run | Not documented | [m1], [c1], [s3] |
| CLI | Yes | Yes | Yes | Not mentioned | No: a GUI for tasks that "would otherwise require complex commands" | [m1], [c1], [s1], [o1] |
| Licence and price | MIT, free | GPL-3.0, free (the separate Mole app is paid) | Apache-2.0, free | Commercial, "Starting at $3.33/month", free trial | Free (donations), no licence or source stated | [m1], [c1], [s1], [o1] |
| Runtime | zsh and macOS tools only | Shell and Go (GitHub language stats). Homebrew, script or Nix install | Python (pip or Homebrew) | Mac app | Mac app | [m3], [c1], [s1] |
| Disk analysis | `mac-ops analyze`: space used by the cleanup targets | `mo analyze`: interactive disk explorer | Not documented | Finds "large and forgotten items" | Not documented | [m1], [c1], [s1], [o1] |
| Processes | `zombie` / `orphan` modules (off, report-only until you set an action) and `monitor kill` | `mo status` shows processes; zombie diagnostics are read-only and terminate nothing | Not documented | Not documented | Not documented | [m1], [c1] |

[m1]: https://github.com/tw93/Mole/blob/c6f5d7eb4cff039044c2c30a5b2ff42f78dba13e/README.md "Mole README: Safety, Features in Detail"
[m2]: https://github.com/tw93/Mole/blob/c6f5d7eb4cff039044c2c30a5b2ff42f78dba13e/AGENTS.md?plain=1#L59 "Mole AGENTS.md, line 59"
[m3]: https://github.com/tw93/Mole "Mole repository: licence and language stats"
[c1]: https://github.com/mac-cleanup/mac-cleanup-py/blob/c8fbdb402dc04cb4e4893b6f752a827470a071b0/README.md "mac-cleanup-py README"
[s1]: https://macpaw.com/cleanmymac "CleanMyMac product page"
[s2]: https://macpaw.com/support/cleanmymac-x/knowledgebase/how-often-run-cleanup-scans "CleanMyMac: how often to run cleanup scans"
[s3]: https://macpaw.com/support/cleanmymac/knowledgebase/cleanmymac-safety "CleanMyMac safety and reliability"
[o1]: https://www.titanium-software.fr/en/onyx.html "OnyX product page"

## Configuration

Every setting is read from an environment variable (`MAC_OPS_...`) first, then `~/.mac-ops/config.plist`, then the built-in default; command-line flags override all three. The scheduled job passes no `MAC_OPS_*` variables, so put lasting settings in config.plist, starting from [`config/default.plist`](config/default.plist). `mac-ops config` prints every setting with its effective value and source.

Details are in `docs/`:

- [Configuration](docs/configuration.md): [settings and config.plist](docs/configuration.md#settings-and-configplist) (every key, environment variable, default and allowed value; age settings; notifications) and [environment variables](docs/configuration.md#environment-variables)
- [Cleanup rules](docs/cleanup-rules.md): [orphan processes](docs/cleanup-rules.md#orphan-processes), the [ignore file](docs/cleanup-rules.md#ignore-file) and the [cache protection policy](docs/cleanup-rules.md#cache-protection-policy)
- [Scheduled execution](docs/scheduling.md): [launchd](docs/scheduling.md#method-1-launchd-recommended), [crontab](docs/scheduling.md#method-2-crontab) and [monitor collection](docs/scheduling.md#method-3-monitor-collection-launchd)
- [Trash, runs and restore in detail](docs/trash-and-restore.md): run manifests, item counts, purge postponement, reconciliation with the index, and how items are moved

## Removing mac-ops

`mac-ops uninstall` removes only the hourly cleanup agent. The monitor agent is separate, so remove both before removing the package; otherwise launchd keeps starting a program that no longer exists:

```bash
mac-ops list-trash          # restore anything you still need first
mac-ops uninstall           # cleanup agent (com.mac-ops.cleanup)
mac-ops monitor unsetup     # monitor agent (com.mac-ops.monitor), if you set it up
brew uninstall mac-ops
```

From a source checkout, `./uninstall.sh` does both agent steps (through `mac-ops uninstall` and `mac-ops monitor unsetup`) and removes crontab lines containing `mac-ops`; both steps run with dry run off, whatever `DryRun` or `MAC_OPS_DRY_RUN` say, and it exits non-zero and names what was not removed if `bin/mac-ops` is missing, a step fails or an agent's plist is still there afterwards. `mac-ops uninstall` and `mac-ops monitor unsetup` themselves fail, keep the plist and say so when the agent is still loaded after `launchctl unload`, so that the removal can be retried. Otherwise remove any crontab lines you added yourself (`crontab -e`). `~/.mac-ops` (trash, logs, run manifests, config) is kept; delete it by hand only when nothing in the trash is needed.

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

### Full Disk Access (optional)

mac-ops works without **Full Disk Access** (FDA). macOS (TCC) protects some folders, for example `~/Library/Safari` and a few app caches under `~/Library/Caches` such as `com.apple.Safari` and `CloudKit`; without FDA, mac-ops cannot read them and skips them. `~/Library/Caches` and `~/Library/Logs` themselves are readable without FDA.

```
System Settings > Privacy & Security > Full Disk Access
```

- **Scheduled agent (launchd):** the agent runs the `mac-ops` script (the path `mac-ops install` prints, also shown by `mac-ops status`), a `#!/bin/zsh` script. For a script started by launchd, macOS checks the interpreter, not the script: granting the `mac-ops` script has no effect (measured on macOS 27). To let the agent read protected folders, grant `/bin/zsh`. This gives **every zsh script on the Mac** Full Disk Access, so it is a trade-off; leaving FDA off is a valid choice.
- **Runs you start by hand:** they use the access of the terminal app they run in. Granting Terminal.app (or iTerm2, Warp, etc.) covers those runs only, not the scheduled agent.

The measurement is recorded in [docs/real-mac-checks.md](docs/real-mac-checks.md#4-full-disk-access).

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

See [docs/project-structure.md](docs/project-structure.md) for every file under `lib/`, `config/` and `tests/`; [CONTRIBUTING.md](CONTRIBUTING.md#project-structure) has the overview.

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

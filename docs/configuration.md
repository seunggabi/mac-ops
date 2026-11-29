# Configuration

Settings, config.plist keys, environment variables and notifications. Back to the [README](../README.md).

## Settings and config.plist

Every setting can be set three ways. The first one found wins:

1. an environment variable (`MAC_OPS_...`)
2. `~/.mac-ops/config.plist` (or the file named by `MAC_OPS_CONFIG_FILE`), using the key path below
3. the built-in default

Command-line flags (`--dry-run`, `--verbose`, `--force`) override all three, so `--dry-run` holds even when config.plist says `DryRun` is false.
The scheduled launchd job passes no `MAC_OPS_*` variables, so use config.plist for settings that should apply to scheduled runs.
Start from [`config/default.plist`](../config/default.plist), which lists every key with its default: `cp config/default.plist ~/.mac-ops/config.plist`.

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
| `Modules.tmp-cleanup.MaxAgeDays` | `MAC_OPS_TMP_MAX_AGE_DAYS` | `3` | integer >= 1 (the threshold of the `/tmp` scan only; `/tmp` is not scanned by decision, see the `tmp` row of the [module table](../README.md#10-cleanup-modules), so on a Mac this setting has no effect. It is still validated and shown by `mac-ops config`, and it does not change `/private/var/folders` or CrashReporter, which use the next two settings) |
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

Age settings: the file modules measure age in three different ways, and by decision they are not unified (#89), because moving any of them to another's rule would move some items earlier than today. `cache` (`MaxAgeDays`, `RecentDays`), `log` and the diagnostic reports move an item from exactly N days (`now - mtime >= N * 86400`). `tmp` (`VarFoldersMaxAgeDays`, `CrashMaxAgeDays`) uses `find -mtime +N`, which takes files more than N+1 days old. `dev`, `browser` and the in-use check of `tmp` keep an item while anything inside it was modified or read after "N calendar days ago". The details are in `lib/modules/tmp-cleanup.zsh`. For JetBrains Toolbox installer DMGs (`~/Library/Caches/JetBrains/Toolbox/download/*.dmg`, #114), `RecentDays` is also the age after which they move, measured from the newer of mtime and ctime (`now - max(mtime, ctime) >= RecentDays * 86400`), so a download that just finished with an old server mtime is kept.

Notifications: a failed run (an ERROR logged or a non-zero exit) shows a macOS notification, scheduled or manual. The same failure (same exit status and the same ERROR messages, with run IDs and timestamps left out) is notified at most once per `Notify.FailureRepeatHours` (default 24); a different failure is notified at once. The last 8 distinct failures are remembered, so two failures that alternate are each notified once per interval. The error and warning counts (notification and run manifest) are this run's own ERROR and WARN lines, parallel modules included; lines other processes write to the same log are not counted. A successful scheduled run is notified only when `Notify.OnSuccess` is true. An item larger than `MaxSingleFileBytes` is skipped with a WARN naming the limit; it does not make the run fail. A module that returns non-zero logs one WARN (`Module <name> failed (exit status N)`, counted with the warnings); the other modules still run and the run's exit status is unchanged.

## Environment Variables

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

## Example: turn on an opt-in module, and back off

The scheduled job reads only config.plist, so make lasting changes there:
```bash
mkdir -p ~/.mac-ops
cp "$(brew --prefix)/opt/mac-ops/libexec/config/default.plist" ~/.mac-ops/config.plist   # once
plutil -replace Modules.dev-cleanup.Enabled -bool true ~/.mac-ops/config.plist           # on
plutil -replace Modules.dev-cleanup.Enabled -bool false ~/.mac-ops/config.plist          # off
mac-ops config | grep DEV                                                                # check
```
For one manual run, the environment variable does the same: `MAC_OPS_MODULE_DEV_CLEANUP_ENABLED=true mac-ops run --dry-run`. Opt-in actions use the same steps, for example `plutil -replace Modules.orphan-app-cleanup.DataAction -string trash ~/.mac-ops/config.plist` (back to `report` to undo).

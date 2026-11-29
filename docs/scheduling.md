# Scheduled execution

The hourly launchd job, crontab as an alternative, and the monitor agent. Back to the [README](../README.md).

## Method 1: launchd (Recommended)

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

## Method 2: crontab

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

## Method 3: Monitor Collection (launchd)

Automatically collect CPU/memory snapshots every 5 minutes:

```bash
mac-ops monitor setup    # Install launchd agent
mac-ops monitor unsetup  # Uninstall
```

Or via crontab:

```cron
*/5 * * * * /opt/homebrew/bin/mac-ops monitor collect >> ~/.mac-ops/.logs/monitor.log 2>&1
```

## Re-registering the agents after an upgrade

After `brew upgrade mac-ops`, check health. When `status` reports an agent as BROKEN or STALE, re-register it:
```bash
mac-ops status
mac-ops uninstall && mac-ops install                  # cleanup agent
mac-ops monitor unsetup && mac-ops monitor setup      # monitor agent
```

To remove mac-ops completely, see [Removing mac-ops](../README.md#removing-mac-ops) in the README.

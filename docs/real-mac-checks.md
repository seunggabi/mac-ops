# Checks on a real Mac (#103)

These checks cannot run in CI or against stubs alone. Each section gives the
commands, the output (trimmed) and the result.

- Date: 2026-11-29 (KST)
- macOS 27.2.1 (build 26B131), Apple Silicon, zsh 5.9, tmux 3.8
- mac-ops: `main` at 1091e5e (1.5.4)

None of these runs touched the installed setup. Before and after the runs,
`launchctl list | grep mac-ops` listed `com.mac-ops.cleanup` and
`com.mac-ops.monitor`, both idle with exit status 0, and `stat ~/.mac-ops` gave
the same inode, mode and timestamps.

The "after" listing has one extra entry, `com.mac-ops.fdaprobe`. It runs
`~/Library/Application Support/mac-ops-fdaprobe/fda-probe`, and its plist
`~/Library/LaunchAgents/com.mac-ops.fdaprobe.plist` has an mtime of 23:04,
during these runs. These runs did not create it: every label they loaded was
`com.mac-ops.selftest.*`. They also left it alone.

Each run used a `mktemp -d` `HOME` and
`MAC_OPS_HOME`, and launchd checks used a throwaway
`com.mac-ops.selftest.<random>` label. No cleanup ran without dry run.

| Check | Result |
|---|---|
| launchd recreates a rotated log at the next spawn | Pass |
| What a real `launchctl load` failure prints | Recorded; `_mac_ops_schedule_load` catches every case |
| Temp-file trap in `install` / `monitor setup` with real INT, TERM and HUP | Pass |
| `monitor kill` in tmux and in `script -q /dev/null` | Pass |
| `monitor kill` in Terminal.app and iTerm2 | Owner (see below) |
| `mac-ops mcp` with the MCP Inspector CLI | Pass |
| `mac-ops mcp` in Claude Desktop or Claude Code | Owner (see below) |
| Full Disk Access: script or `/bin/zsh` | Measured: `/bin/zsh` is checked, not the script |

## 1. launchd log rotation (#82)

### launchd recreates a renamed log

A throwaway agent wrote one line to stdout and one to stderr on each spawn.
Its `StandardOutPath` and `StandardErrorPath` were
`$MAC_OPS_HOME/.logs/launchd-std{out,err}.log`, the names that
`mac_ops_schedule_rotate_logs cleanup` rotates. The function itself was called
the way `tests/test-fixes-60-scheduling-cli.zsh` calls it, with a lower size
threshold:

```zsh
launchctl load "$P"                                  # RunAtLoad: first spawn
for i in 1 2 3; do launchctl kickstart "gui/$(id -u)/$LABEL"; sleep 1.5; done
MAC_OPS_LOG_MAX_SIZE=20 zsh -f -c 'setopt ERR_EXIT; source "$1/lib/core/schedule.zsh";
  mac_ops_schedule_rotate_logs cleanup; print ROTATE-RC=$?' _ "$REPO"
launchctl kickstart "gui/$(id -u)/$LABEL"
```

```text
=== after 4 spawns: 52 bytes each
=== mac_ops_schedule_rotate_logs cleanup (MAC_OPS_LOG_MAX_SIZE=20)
ROTATE-RC=0
480070385 -rw-r--r--  52  launchd-stderr.log.1
480070384 -rw-r--r--  52  launchd-stdout.log.1
=== kickstart again
480073741 -rw-r--r--  13  launchd-stderr.log      <- new file, new inode
480070385 -rw-r--r--  52  launchd-stderr.log.1
480073740 -rw-r--r--  13  launchd-stdout.log      <- new file, new inode
480070384 -rw-r--r--  52  launchd-stdout.log.1
launchd-stdout.log: out 23:07:56
launchd-stderr.log: err 23:07:56
```

Result: **pass**. launchd opens `StandardOutPath` / `StandardErrorPath` again
at each spawn. It creates the missing files, and the renamed `.1` files keep
the earlier output. The `monitor-std{out,err}.log` names go through the same
loop in the same function.

### What a real `launchctl load` failure prints

`launchctl load` output and exit code, then `_mac_ops_schedule_load` from
`lib/core/schedule.zsh` on the same plist, all under throwaway labels:

| Case | `launchctl load` exit | Output | `_mac_ops_schedule_load` |
|---|---|---|---|
| Label already loaded | 0 | `Load failed: 5: Input/output error` | fails (matches `load failed`) |
| Malformed XML | 0 | same | fails |
| Valid plist, no `ProgramArguments` | 0 | same | fails |
| File does not exist | 0 | same | fails |
| `ProgramArguments` names a missing executable | 0 | (empty), label listed | succeeds (rc 0, run on its own under a fresh label) |

Each `Load failed` line is followed by
``Try running `launchctl bootstrap` as root for richer errors.``

For the missing executable, the failure shows only at spawn: after
`launchctl kickstart`, `LastExitStatus` changed from 0 to 19968 (exit status 78).

Findings:

- On macOS 27, `launchctl load` exits 0 on every failure. The text is always
  `Load failed: 5: Input/output error`, whatever the cause. The output check
  for `load failed` in `_mac_ops_schedule_load` is what catches it; the exit
  code alone would not. The error mac-ops logs therefore says
  `(exit 0: Load failed: 5: Input/output error ...)`, so the cause has to come
  from `plutil -lint` (already run before the load) or `launchctl bootstrap`.
- A plist whose program does not exist loads without any message. Install
  always writes its own existing path, and `mac-ops status` reports a missing
  program as `BROKEN` (`program_state`), so this is not a bug. A load alone
  does not prove the agent can start, though.

### Temp-file trap in `install` / `monitor setup` with a real signal

Both commands call `mac_ops_schedule_install`. The harness
(`zsh -f`) sourced `lib/core/{config,logger,schedule}.zsh` with:

- `HOME` and `MAC_OPS_HOME` set to a `mktemp -d` dir;
- `launchctl` as a shell function that only records its arguments (checked with
  `whence -w` before the call);
- `plutil` as a function that sleeps 15 s and then runs the real `plutil`, so
  the signal arrives while the rendered `.plist.new.XXXXXX` exists.

SIGINT was sent with a real Ctrl-C (tmux `send-keys C-c`, so the terminal
signals the whole foreground group). SIGTERM and SIGHUP went to the harness
PID only.

```text
during render:   .com.mac-ops.monitor.plist.new.NnEQWc   (-rw-------)
Ctrl-C:          rc=130, LaunchAgents now: []  (no launchctl calls)
SIGTERM:         rc=143 after 15s, LaunchAgents now: []  (no launchctl calls)
SIGHUP:          rc=129 after 15s, LaunchAgents now: []  (no launchctl calls)
```

Result: **pass**. The temp file is removed with the expected exit code each
time, and launchctl is never called. A signal sent only to the zsh PID runs the
trap after the current foreground child returns. That child was the stalled
`sleep 15` here; in a real install it is `plutil`, which returns at once. A
Ctrl-C reaches the child as well, so the trap runs at once.

## 2. `monitor kill` in a real terminal (#95)

`kill` is a shell builtin, so it cannot be stubbed through `bin/mac-ops`. The
harness sources `lib/` the way `tests/test-fixes-89-monitor-kill-session.zsh`
does and replaces `kill` with a function that records its arguments; `ps` is
real. It runs `_mac_ops_monitor_kill_allowed`, then `mac_ops_monitor_kill 0`
with each PID typed at the prompt. A threshold of 0 lists every process; the
listing below is cut down to the test PIDs.

The tmux setup used a private socket (`tmux -L mo103<random>`), torn down
afterwards:

- window 1 (`ttys008`): `sleep 600 &` -> PID 40215, its own group;
- window 2 (`ttys009`): `sleep 602 &` from the interactive shell -> PID 40216,
  its own group, same terminal as the caller;
- the harness in window 2 starts `sleep 603 &` -> same process group as the
  caller.

tmux, caller on `ttys009`:

```text
whence kill: kill: function
self: 22668 pgid/tty: 22668 ttys009
pid 40215 pgid/tty/comm: 40215 ttys008  sleep
pid 40216 pgid/tty/comm: 40216 ttys009  sleep
pid 22673 pgid/tty/comm: 22668 ttys009  sleep
allowed 40215
refused 40216: in the terminal session of this shell (ttys009)
refused 22673: in the process group of this shell
  40216    sleep   1.0 MB   (listed)
  40215    sleep   1.0 MB   (listed)
  22673    sleep   1.0 MB   (listed)
typed 40215: ✓  SIGTERM sent to sleep (PID 40215)      recorded kill args: [-15 40215]
typed 40216: ⚠  Skipping protected process: sleep (PID 40216): in the terminal session of this shell (ttys009)   recorded: []
typed 22673: ⚠  Skipping protected process: sleep (PID 22673): in the process group of this shell                recorded: []
```

Inside `script -q /dev/null` (new pty `ttys007`), run from window 2:

```text
self: 35329 pgid/tty: 35329 ttys007
allowed 40215                       (ttys008)
allowed 40216                       (ttys009: now another terminal)
refused 35343: in the process group of this shell
typed 40215: SIGTERM sent, recorded [-15 40215]
typed 40216: SIGTERM sent, recorded [-15 40216]
typed 35343: Skipping protected process ... in the process group of this shell, recorded []
```

Result: **pass**. Processes on other terminals are offered and allowed. The
caller's process group and the caller's terminal are refused with the reason
shown. Nothing was signalled; the sleeps ended with the tmux server.

**Terminal.app and iTerm2 were not tested.** They cannot be driven from an
agent session. Owner steps are in the checklist below.

## 3. `mac-ops mcp` with a real MCP client (#96)

Client: the official MCP Inspector CLI, `@modelcontextprotocol/inspector@2.17.0`.
The server environment is passed explicitly, because stdio clients do not
always pass on the caller's environment:

```zsh
T=$(mktemp -d); export MCP_CATALOG_PATH=$T/catalog.json
I=(npx -y @modelcontextprotocol/inspector@2.17.0 --cli)
E=(-e MAC_OPS_HOME=$T/mo -e HOME=$T/home)
$I $E "$REPO/bin/mac-ops" mcp --method tools/list
$I $E "$REPO/bin/mac-ops" mcp --method tools/call --tool-name status
$I $E "$REPO/bin/mac-ops" mcp --method tools/call --tool-name runs --tool-arg count=5
$I $E "$REPO/bin/mac-ops" mcp --method tools/call --tool-name runs --tool-arg count=0
```

```text
tools/list: status, config, runs, list-trash, run-dry-run
            every tool: {"readOnlyHint":true,"destructiveHint":false,
                         "idempotentHint":true,"openWorldHint":false}
            runs: count integer, minimum 1, maximum 1000; the rest take no arguments
status:   "isError": false
          [INFO] no runs recorded yet (<T>/mo/runs)
          === Health ===  Last run: none recorded (<T>/mo/runs) ...
          Agent com.mac-ops.cleanup: loaded / Agent com.mac-ops.monitor: loaded
          === launchd Agent ===  No agent plist in <T>/home/Library/LaunchAgents
runs 5:   "isError": false  No runs recorded in <T>/mo/runs
runs 0:   "isError": true   Invalid arguments: count must be an integer from 1 to 1000
```

Result: **pass**. Handshake, tool list and both tools work through a real
client. The paths in the output show that the server used the mktemp home.
`status` and `runs` did not create `$T/mo`. The two `loaded` lines are read
from launchd by label and are read-only.

Claude Desktop and Claude Code were not configured; that is the owner's choice
(see below).

## 4. Full Disk Access

Measured on 2026-11-29, macOS 27.2.1, mac-ops 1.5.4, by the owner.

A launchd LaunchAgent ran a `#!/bin/zsh` script, the same structure as
`com.mac-ops.cleanup`, which runs `/opt/homebrew/opt/mac-ops/libexec/bin/mac-ops`.
The script tried to read `~/Library/Safari`, a TCC-protected folder.

| Full Disk Access granted to | `~/Library/Safari` from the launchd script |
|---|---|
| Nothing | `DENIED (Operation not permitted)` |
| The script path | `DENIED` (retried after a few seconds) |
| `/bin/zsh` | `READABLE` |

For a launchd-started zsh script, TCC checks the interpreter `/bin/zsh`, not
the script path, so granting the `mac-ops` script does nothing. The owner then
removed the `/bin/zsh` grant again, because it gives every zsh script Full Disk
Access.

### Which folders are protected

With no grant (`/bin/zsh` removed), a throwaway LaunchAgent
(`com.mac-ops.selftest.<random>`, `#!/bin/zsh`) listed these paths. The same
paths were readable from the FDA-granted terminal, and the denied folders are
owned by the user with normal modes, so the denials are TCC, not file
permissions.

| Path | Without FDA |
|---|---|
| `~/Library/Caches` | Readable |
| `~/Library/Logs` (and every subfolder) | Readable |
| `~/Library/Safari`, `~/Library/Mail`, `~/Library/Messages` | Denied |
| `~/Library/Containers/com.apple.Safari` | Denied |
| `~/Library/Caches/` `CloudKit`, `com.apple.Safari`, `com.apple.Safari.SafeBrowsing`, `com.apple.Music`, `com.apple.TV`, `com.apple.HomeKit`, `com.apple.homed`, `FamilyCircle`, `familycircled`, `com.apple.findmy.fmfcore`, `com.apple.findmy.fmipcore`, `com.apple.ap.adprivacyd`, `com.apple.containermanagerd` | Denied |

So `~/Library/Caches` and `~/Library/Logs` do not need Full Disk Access; only
some folders inside `~/Library/Caches` (and other folders such as
`~/Library/Safari`) do. This matches the hourly agent running without FDA.

## Owner checklist

First, upgrade the installed copy: `brew upgrade mac-ops`. On this Mac it was
1.5.3 (`/opt/homebrew/Cellar/mac-ops/1.5.3`). The `monitor kill` session
refusal and `mac-ops mcp` were added in 1.5.4. On 1.5.3, the `monitor kill`
steps below would send a real SIGTERM without the session guard.

### `monitor kill` in Terminal.app and iTerm2

In each app:

1. Tab A: `sleep 600 & echo $!` (note PID A).
2. Tab B: `sleep 601 & echo $!` (note PID B), then
   `mac-ops monitor kill 0` and type PID A. Expected: `SIGTERM sent to sleep (PID A)`.
3. In tab B again: `mac-ops monitor kill 0`, type PID B. Expected:
   `Skipping protected process: sleep (PID B): in the terminal session of this shell (ttysNNN)`.
4. In tab B: `mac-ops monitor kill 0`, type the PID of the tab's shell (`echo $$`).
   Expected: `Skipping … this shell or one of its parent processes`.

Threshold 0 lists every process. Answer only with the PIDs above; `all` would
send SIGTERM to every process allowed.

### Claude Desktop / Claude Code

Claude Desktop, `~/Library/Application Support/Claude/claude_desktop_config.json`:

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

Claude Code: `claude mcp add mac-ops -- /opt/homebrew/bin/mac-ops mcp`.

Restart the client, then ask it to call the `status` and `runs` tools.

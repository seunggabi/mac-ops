# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [2.1.1] - 2026-12-13

### Fixed
- `install`: the star offer now stays silent (no output, no `gh` call, no marker) when stdout is not a terminal, when `CI` is set and when running as root, like the other installers (#145)

## [2.1.0] - 2026-12-13

A one-time, opt-in offer to star the repository at the end of `mac-ops install`.

### Added
- `install`: at the end, offers once to star `seunggabi/mac-ops` on GitHub through `gh`. Nothing is shown when the account has already starred it. Only an answer starting with `y` stars it; Enter, EOF, Ctrl-C and 60 seconds without an answer all count as no. When `gh` is missing, not signed in or fails, one line with the repository link is printed instead of a question. Nothing happens without a terminal. The offer is recorded in `~/.mac-ops/star-offered` and never repeated; `MAC_OPS_NO_STAR=1` turns it off. The install result is never changed (#142)

## [2.0.1] - 2026-11-30

Reports for JetBrains rollback copies and virtualenvs whose interpreter is
gone, Toolbox installer DMGs of installed builds moved by cache-cleanup, and
one log line per refusal.

### Added
- `analyze`: reports JetBrains rollback copies under `~/Library/Caches/JetBrains`: `Toolbox/backup` with its size and the builds it holds, and each `<Product><YYYY.N>` IDE cache folder for which the same product has a higher version (compared numerically, so 2025.10 is newer than 2025.9), with its size, and that removing them ends rollback to that version (a perpetual licence may cover only the older one). mac-ops keeps them. Report only, marked "(included in System Cache)" and not added again to "Total Reclaimable Space"; nothing is printed when there is nothing to report (#115)
- `dev`: reports pre-commit virtualenvs whose interpreter is gone (`repo*/py_env-*` under `$PRE_COMMIT_HOME`, else `$XDG_CACHE_HOME/pre-commit`, else `~/.cache/pre-commit`, with `pyvenv.cfg` and a dangling `bin/python` symlink chain, for example after Homebrew `python@3.11` was removed): path, size and the missing interpreter, noting that `pre-commit run` rebuilds them. A count/total summary is logged at INFO; each venv at DEBUG, and at INFO in dry-run. Report only: never moved, not counted, and the existing dev candidates are unchanged. Covers pre-commit environments only; tool venvs outside the dev roots are a follow-up (follow-up: tool venvs) (#116)
- `dev`: also reports tool virtualenvs whose interpreter is gone, with the same test (`pyvenv.cfg` and a dangling `bin/python` symlink chain) under the default roots of each tool or the location set in its environment variable: pipx (`$PIPX_HOME/venvs/*`, else `~/.local/pipx/venvs/*` and `${XDG_DATA_HOME:-~/Library/Application Support}/pipx/venvs/*`), poetry (`$POETRY_VIRTUALENVS_PATH/*`, else `${POETRY_CACHE_DIR:-~/Library/Caches/pypoetry}/virtualenvs/*`), pyenv-virtualenv (`${PYENV_ROOT:-~/.pyenv}/versions/*/envs/*`), virtualenvwrapper (`${WORKON_HOME:-~/.virtualenvs}/*`), uv tool (`${UV_TOOL_DIR:-${XDG_DATA_HOME:-~/.local/share}/uv/tools}/*`) and hatch (`${HATCH_DATA_DIR:-~/Library/Application Support/hatch}/env/virtual/*/*/*`): path, size, tool and the missing interpreter. A venv under two roots is reported once. A count/total summary is logged at INFO; each venv at DEBUG, and at INFO in dry-run. Report only: never moved, not counted. Locations set only in a tool's config file, and venvs outside these roots, are not scanned (#136)
- `cache`: moves JetBrains Toolbox installer DMGs (`~/Library/Caches/JetBrains/Toolbox/download/*.dmg`) to the trash once they are older than `RecentDays` (7 days) by the newer of mtime and ctime, are regular files (not symbolic links) and are not open, through the `cache-file` selection profile (reason `toolbox-installer-dmg`). A DMG over `MaxSingleFileBytes` is skipped with a warning like any other item. The rest of `~/Library/Caches/JetBrains` stays protected: `Toolbox/backup` (rollback builds), the IDE cache folders, the download journal and every non-.dmg file (#114)

### Changed
- log: one line per refusal in the file modules. browser no longer logs a second WARN (`Skipping due to size guard exceeded: …`) after the size guard's own line; tmp no longer logs a second DEBUG line (`top-level item …: in use or protected`) for a top-level file the in-use check refused, whose reason is already logged; cache logs a user-ignored top-level file as `User ignore (path): …` at DEBUG like every other module, where it logged nothing. What moves is unchanged (#132)

## [2.0.0] - 2026-11-30

The end of the #60, #61 and #89 backlogs, released as a new major version.
Read "Upgrading from 1.5.x" first.

Upgrading from 1.5.x:
- Configuration, the trash index, run manifests and the launchd agents are
  read as before; nothing needs to be migrated or reinstalled.
- `purge --all` is the one new command that deletes data. It runs only in a
  terminal, after you type `yes`, and is not offered over `mac-ops mcp`.
- A file module now refuses to move anything when the user ignore check is
  not loaded (it used to move the item).
- `Modules.tmp-cleanup.MaxAgeDays` is documented as having no effect on a
  Mac, because `/tmp` is not scanned, by decision. The setting is still
  accepted.
- Full Disk Access is optional. For the scheduled agent it applies to
  `/bin/zsh`, not to the mac-ops script.
- Internally, module dispatch and item selection each moved behind one
  function (#61). Each step was proven identical to the code before it.

### Added
- `analyze`: reports the size of downloaded Aerial wallpaper and screensaver videos (`~/Library/Application Support/com.apple.wallpaper/aerials/videos` and the older `/Library/Application Support/com.apple.idleassetsd/Customer`), with where to remove them (System Settings) and, when both exist, that they can be APFS clones of each other so `df` decides what removing them frees. Report only: not part of "Total Reclaimable Space". Test roots: `MAC_OPS_AERIALS_USER_DIR`, `MAC_OPS_AERIALS_SYSTEM_DIR` (#117)
- `mac-ops purge --all`: deletes every item in the trash, not only expired
  ones (refused restores and items kept past their expiry too). It runs only
  when stdin and stdout are a terminal, prints the count, total size and the
  oldest and newest item, and deletes only after the word `yes` is typed
  (anything else, or end of input, aborts with exit 1). It holds the run lock
  from the summary to the end and is refused while a run holds it. The
  deletion is the trash store's own purge pass (`mac_ops_trash_expire --all`,
  same index lock, reconcile and path checks); a file the index does not list
  is indexed by that pass and kept. `--dry-run` prints the summary only. It is
  not an MCP tool. Plain `purge` is unchanged (#89)

### Changed
- docs: CONTRIBUTING no longer says all code runs under ERR_EXIT. Module code runs inside `if ! mac_ops_run_modules`, where zsh suspends ERR_EXIT and the ZERR trap, so modules must check their own errors; `bin/mac-ops` says so at the call. No behaviour change (#122)
- docs, `install`: Full Disk Access is optional (protected folders are skipped); for the scheduled agent grant `/bin/zsh`, which gives every zsh script FDA, because granting the `mac-ops` script has no effect (measured on macOS 27); `~/Library/Caches` and `~/Library/Logs` need no FDA (#103)
- docs, tmp: `/tmp` is not scanned, by decision: scanning it would widen what
  mac-ops touches, `/private/tmp` also holds other users' and system files,
  and macOS cleans `/tmp` itself (on macOS 27 the `com.apple.tmp_cleaner`
  LaunchDaemon, `/usr/libexec/tmp_cleaner`, deletes files under `/tmp` not
  accessed, modified or changed for more than 3 days). The README, the module
  header and the characterization marker say so. No behaviour change (#89)
- docs, tmp: `Modules.tmp-cleanup.MaxAgeDays` is the threshold of the `/tmp`
  scan only, so on a Mac it has no effect; the README states exactly that and
  that it does not change `/private/var/folders` or CrashReporter. The
  setting is kept (#89)
- docs: the three age checks of the file modules stay as they are, by
  decision, because unifying them would move some items earlier; the comment
  in `lib/modules/tmp-cleanup.zsh` and the README say so (#89)
- `demo/demo.gif` is re-recorded with 1.5.4 in a synthetic HOME built by the new `demo/demo-env.zsh`, so it shows no real username, paths or apps (#89)

### Fixed
- file modules (log, tmp, cache, browser, dev, orphan-app): when the user ignore check is not loaded (`lib/core/ignore.zsh` not sourced), an item is no longer moved. The missing helper returned 127, which read as "not ignored", so the item moved; now the item is refused with the reason "user ignore check unavailable" and one WARN line naming it, as the process killers do (#77, #84). Nothing changes when the helper is loaded (#131)
- `run`: a file module stopped by `ParallelTimeoutSeconds` is now counted. It writes no statistics file, so what it moved to the trash before it was stopped was missing from `cleaned_items` in the run manifest, from the report and from the notification; the runner now counts it from the run's move list (items, bytes, data items) and logs one INFO line per such module. Moves are unchanged, and a module that ends normally is counted as before. Not in dry-run, which has no move list (#121)
- `run` no longer prints `find_result='<mtime> <count>'` lines for the second and later cache bundles, and `monitor kill` no longer prints `gb=<n>` for the second and later processes of 1 GB or more: a value-less `local` inside a loop is now declared once, before the loop (#89)

## [1.5.4] - 2026-11-29

Follow-ups from #89 and the read-only MCP server (#79). Nothing is moved,
purged or signalled that 1.5.3 would have left alone: `monitor kill` and the
orphan-killer dry-run count do less, the timeout waits longer before SIGKILL.
Read the entries marked "Behaviour change".

### Added
- `mac-ops mcp`: a read-only MCP server on stdin/stdout for MCP clients
  without a shell, such as Claude Desktop. Tools: `status`, `config`, `runs`
  (integer `count`), `list-trash` and `run-dry-run`; `run`, `purge`,
  `restore`, `install`, `uninstall` and `monitor` are never exposed. The
  JSON-RPC loop runs in `/usr/bin/osascript -l JavaScript` (part of macOS),
  so there is no new dependency. See "MCP server" in the README (#79)
- The run manifest has a `timed_out_modules` list (the file modules stopped
  by the timeout, `[]` when none), the timeout warning names them, and
  `mac-ops status` shows them for the last run. Manifests without the field
  still read (#89)

### Changed
- Behaviour change: `monitor kill` also refuses every other process of the
  calling shell's session: the same process group, or the same controlling
  terminal (macOS `ps` reports no session ID, so the terminal stands for the
  session). Fail-closed: when the group or terminal of the shell or of the
  PID cannot be read, or the shell has no controlling terminal, nothing is
  signalled. Processes in other terminals or without a terminal are
  unaffected (#89)
- A file module past `ParallelTimeoutSeconds` now has 5 s between SIGTERM
  and SIGKILL (was 1 s), set with `MAC_OPS_PARALLEL_KILL_GRACE_SECONDS`
  (environment only). The wait ends as soon as the module's processes are
  gone, so a module that obeys SIGTERM is not held for the whole period (#89)
- A module that returns non-zero (a parallel file module, a process module
  or `--module`) logs one WARN `Module <name> failed (exit status N)`, counted
  in the manifest `warnings` and the notification; before, a failing file
  module was not reported at all. Modules that already log their own WARN or
  ERROR before failing (brew, cache, browser, orphan-app) now add one more
  WARN. The run's exit status and the other modules are unchanged (#89)
- Trash internals use the private naming convention: `_mac_ops_index_read`,
  `_mac_ops_index_write`, `_mac_ops_index_add`, `_mac_ops_trash_reconcile`
  and `_MAC_OPS_RUN_MOVES_FILE`. Only `lib/core/trash.zsh` and the tests
  used them; no behaviour change (#89)

### Fixed
- Behaviour change: orphan-killer in `--dry-run` no longer adds the
  candidates it would send SIGTERM to the run's processes figure (run report
  "Processes terminated", notification, manifest `killed_processes`). Only a
  SIGTERM actually sent is counted, as zombie-killer already did; the dry-run
  count also skipped the re-check a real run makes before the signal, so it
  could be higher than a real run's. The dry-run log line still says how many
  would be sent SIGTERM (#89)
- A module subshell that outlives an aborted run no longer tags its later
  moves with that run's ID or re-creates the run's move list, so
  `restore --run` restores only what the manifest lists. Those moves stay
  in the trash and are restorable by path. A move is tagged only while the
  run's move list exists; a run whose move list could not be created now
  tags nothing (its manifest lists no moves either) (#89)

## [1.5.3] - 2026-11-29

The backlog from the 1.5.0 to 1.5.2 reviews (#60). Every change makes a run
move or signal the same or less than 1.5.2, report more accurately, or fail
more clearly. Read the entries marked "Behaviour change".

### Changed
- Behaviour change: browser caches have an age limit. Only items with nothing
  inside modified or read within `Modules.browser-cleanup.MaxAgeDays` /
  `MAC_OPS_BROWSER_CACHE_MAX_AGE_DAYS` days (default 30, as the cache
  module's MaxAgeDays; a value that is not a whole number >= 1 uses 30) are
  moved; before there was no age limit and every item was moved while the
  browser was not running. For close to the old behaviour set
  `Modules.browser-cleanup.MaxAgeDays` to 1 (the smallest value; items used
  in the last day are still kept) (#60)
- Behaviour change: cache: an installed app now also protects the caches of
  the same vendor prefix (`com.example.*`) and of sub-identifiers, matched
  case-insensitively, so fewer caches are moved. "Installed" now uses the
  shared collector of the orphan-app module (adds `/System/Applications`,
  Spotlight, Homebrew Caskroom, launchd labels and nested helper bundles) on
  top of the `/Applications` and `~/Applications` scan, and the running-app
  check is the shared one (sub-identifiers, vendor, app name) instead of an
  exact bundle-ID match. Both only keep more caches: a fixture differential
  against the previous version moved a subset of what it moved (#60)
- log: the logs of a running app are kept (folder name below `~/Library/Logs`,
  or a file name up to its first `.` or `_`, matched like the cache module's
  running-app check), and nothing is moved in a run where the running-app
  list cannot be built (#60)
- cache, dev: the cleaned-item count is now one per item moved to the
  trash, as in the log, tmp and browser modules. cache counted every file
  inside a moved directory; dev added 1 per tool and counted nothing in
  `--dry-run` (now it counts the items a real run would move). The
  definition is in the README (#60)
- docker, README: the prune age limit is the image's creation (build) date,
  not its pull date (`until=<N>h` matches `Created`); the README, the module
  header and the module's log lines now say so. No behaviour change (#60)
- tmp, README: a symlinked scan root such as `/tmp` is not followed (as
  before); the log now says so on every run, and the README states that
  nothing in `/tmp` is moved and `Modules.tmp-cleanup.MaxAgeDays` has no
  effect today (#60)
- docs: the three age checks of the file modules (exact `N * 86400` seconds;
  `find -mtime +N`, which `/usr/bin/find` on macOS 27 was measured to read as
  more than N+1 days; and the calendar cutoff with modified-or-read checks)
  are described in `lib/modules/tmp-cleanup.zsh`; the README notes the
  one-day offset of the tmp settings. They are not unified, since that would
  move some items earlier (#60)
- Behaviour change: a purge pass that runs more than 48 hours after the
  previous one (recorded in `~/.mac-ops/.trash-purge.state`) and would purge
  more than half of the trash at once keeps the due items 24 more hours, at
  most once per item (marked `gap_postponed`), with one WARN. It never purges
  earlier than before; without a recorded time it does nothing (#60)
- A verified copy whose source cannot be removed (parent directory not
  writable) is no longer reported as "Moved to trash" or counted as cleaned.
  If the source is intact the trashed copy is removed again ("Not moved");
  if it was partly removed the copy stays, restorable ("Partly moved") (#60)
- A move made after the run ended no longer carries that run's tag, so
  `restore --run` restores only what the run's manifest lists (#60)
- `restore --run` names items whose index record is ignored (quarantined)
  and counts them as "held by an ignored index record" instead of "no
  longer in the trash" (#60)
- An ignored (quarantined) index record is warned about once, not in every
  process (`~/.mac-ops/.trash-quarantine.state`), and `status` prints an
  `Ignored:` line with their number (#60)
- A move refused because `~/.mac-ops/.tmp` cannot hold the open-files list
  now says so instead of "lsof missing or failed" (#60)
- `list-trash` and `status` print sizes as "1.5 GB", like every other size
  (#60)

### Fixed
- `install`, `monitor setup`: the plist placeholders are substituted in one
  pass, so a program path or `MAC_OPS_HOME` that contains the text
  `REPLACEME_MAC_OPS_HOME` or `REPLACEME_MAC_OPS_BIN` is written unchanged
  (#60)
- `install`, `monitor setup`: an interrupt (Ctrl-C, TERM, HUP) while the
  plist is rendered no longer leaves the temp file behind (#60)
- `install`, `monitor setup`: the new plist is rendered beside the installed
  one and renamed into place, so an installed plist that cannot be written
  in place (read-only file) no longer leaves the agent unloaded, a temp file
  that cannot be created leaves the old agent loaded and untouched, and a
  failed rename loads the previous agent again (#60)
- `install`, `monitor setup`: a plist that launchctl does not load is no
  longer left in `~/Library/LaunchAgents`: the previous plist is put back
  and loaded again, or on a first install the new plist is removed (#60)
- `uninstall`, `monitor unsetup` (and so `uninstall.sh`): when the label is
  still loaded after `launchctl unload`, the command logs an ERROR, keeps
  the plist so the removal can be retried, and exits 1; before, the failure
  was ignored and the plist deleted while the agent stayed loaded (#60)
- `status`: an agent whose program path is a directory is reported BROKEN
  ("plist points at a directory, not an executable file") instead of OK; a
  directory passes the execute test (#60)
- launchd logs (`launchd-stdout.log`, `launchd-stderr.log`,
  `monitor-stdout.log`, `monitor-stderr.log`) were never rotated. A
  scheduled run (cleanup agent) and `monitor collect` (monitor agent) now
  rename their agent's log to `<name>.1` when it is larger than 5 MB,
  keeping one previous file; no new agent (#60)
- `install`: the Full Disk Access hint names the program the agent runs and,
  when it is a script, its `#!` interpreter (`/bin/zsh`), because macOS may
  attribute a script's file access to the interpreter (#60)
- Argument parsing: `restore -h` printed nothing useful (it took `-h` as the
  path); `-h`, `--help` or `help` anywhere now prints the help and runs
  nothing (also `-h monitor` and `monitor --help`; `monitor -h` stays the
  hourly view). Two command words (`status purge`) are refused with exit 1
  instead of the last one running (#60)
- `help`, README: `purge` deletes only expired trash items; no command
  empties the whole trash (documented, no new command) (#60)
- `help`, README: a `restore` path that starts with `-` must be written as
  `./-name` (#60)
- dev: Xcode DerivedData is skipped when its folder has size 0 (only empty
  trees or 0-byte files), as CoreSimulator and the package caches already
  were; before, such old empty items were moved (#60)
- analyze: "Total Reclaimable Space" counts every byte once. The Chrome,
  Firefox and (default location) Homebrew caches live in `~/Library/Caches`
  and are already part of "System Cache"; they are still listed, marked
  "(included in System Cache)", but no longer added again. The `/tmp` figure
  no longer adds the scan root on top of its own children (#60)
- A parallel module that runs past `ParallelTimeoutSeconds` is now ended
  with its child processes (a `find`, a copy): SIGTERM to the module and
  every process below it, then SIGKILL after 1 s to the same processes
  still running (same PID and start time). Only valid PIDs present in one
  `ps` snapshot are signalled; when `ps` gives no table, the module's own
  PID alone still gets SIGTERM and then SIGKILL, as before. Before, only the module subshell was
  signalled and its children kept running after the run released the lock
  (#60)
- Failure notifications remember the last 8 distinct failures instead of
  one, so two failures that alternate are no longer notified on every run;
  run IDs and timestamps in an ERROR message no longer make every hour a
  "new" failure. The state file keeps its `<epoch> <sha256>` lines (#60)
- The error and warning counts of the notification and of the run manifest
  (`errors`, `warnings`, same fields) are counted where an ERROR or WARN
  is logged, parallel modules included, instead of by parsing the log
  file: lines another mac-ops process writes to the same log, and a log
  rotation during the run, no longer change them. They now also include a
  WARN logged while the configuration is read (an invalid setting), which
  the log-position count skipped. Logging never fails when the event file is
  lost (the counts are then read from the log); event files of killed runs
  are removed after 7 days (#60)
- zombie, orphan-killer: no process is signalled unless the ignore rules
  were loaded (reason "user ignore rules not loaded"). Before, a run that
  skipped `mac_ops_ignore_load` let every ignore check pass silently. An
  ignore file that exists but cannot be read still stops the run before any
  module, now with an ERROR naming the file and the fix (before: a shell
  redirection error); a directory or dangling symlink in its place, which
  was taken as "no ignore file", now stops the run the same way. No ignore
  file still means no rules (#60)
- zombie: an ignore rule given as the full executable path under
  `[process]` now protects the parent, as it already did for orphan-killer
  (#60)
- zombie: each SIGCHLD actually sent is counted in the run's processes
  figure (`killed_processes`); it was never counted (#60)
- A refused item whose path resolves elsewhere (a symlink, or a symlinked
  parent directory) is logged by the path it was given, with the resolved
  path or symlink target added ("Protected path: <item> (resolves to
  <path>; rule: ...)"); it used to name only the resolved target. What is
  refused is unchanged (#60)
- `mac_ops_process_is_protected` (0 = protected) replaces the inverted
  `mac_ops_is_process_protected` in the process modules and `monitor
  kill`; the old name is kept for compatibility. `monitor kill` now refuses
  every PID when the protected-process helper is not loaded (#60)
- README: the mac-optimize paragraph lists the skill's invocation words, its
  record directory and which mac-ops commands it runs only on your pick (#60)

## [1.5.2] - 2026-11-29

Follow-up fixes from the 1.5.0 and 1.5.1 reviews. Two behaviour changes in the
trash (both only keep items longer), stricter process-kill checks, and safer
agent install and uninstall.

### Changed
- CHANGELOG: 1.1.0 to 1.1.8 have one entry each with its release date, and
  1.1.0, 1.1.5 and 1.3.0 say more exactly what changed (#60)
- `run --dry-run` by hand while another run holds the lock now prints
  "Nothing was previewed: run PID <pid> holds the run lock (started <age>
  ago)" on stderr and exits 1 instead of exiting 0 having previewed nothing.
  A scheduled run and a real run that meet the lock still exit 0 (#68)
- `monitor kill` now also skips security software (executable path or name
  matches the shared security keywords) and the shell it was started from
  and every parent process of it. Both checks fail closed: when the keyword
  helper is not loaded or the parent chain cannot be read, nothing is
  signalled. Before, only the protected-name list was checked (#68)
- Behaviour change: a restore refused because the original location exists
  again keeps the trashed copy for a full retention period from the refusal
  (never shortened), says until when and where it is, and `status` /
  `list-trash` count such items. Before: the copy expired on its old schedule
  with no notice (#75)
- Behaviour change: the first real purge pass of a different mac-ops version
  keeps anything due in that pass 24 more hours, at most once per item (the
  item is marked `version_postponed`; a failed version record or two
  alternating versions cannot postpone it again), and when it postponed
  something it warns and notifies once (old/new version, item count, items
  expiring within 24 hours, earliest expiry); a version that cannot be
  recorded is logged as ERROR and then nothing is notified. When the
  postponement cannot be saved, only
  items due less than 24 hours ago are kept, for that pass, with an ERROR
  and no notice; the rest are purged as before. `status` shows the recorded
  version. 1.5.1 and earlier record no version, so the first purge after
  upgrading from them counts as a version change (the notice says "an
  unknown earlier version"). Before: an upgrade could purge at once with no
  notice (#75)

### Fixed
- cache, browser: every item now passes the protected-path check
  (whitelist) before it is moved; cache bundle directories and browser
  cache items were not checked one by one. An item matched by an ignore
  rule is no longer announced as being cleaned (#71)
- dev: every item (DerivedData, CoreSimulator, CocoaPods, npm, yarn, pnpm,
  pip, Gradle) now passes the protected-path check and the size guard
  before the ignore rules, in the order log and tmp use. A dev cache item
  larger than `MaxSingleFileBytes` (default 2147483648 bytes, 2 GiB) is now
  skipped with a WARN on every run; raise `MaxSingleFileBytes` or run with
  `--force` to move it (#71)
- dev: CoreSimulator caches get the same 30-day age limit and ignore rules
  as DerivedData and count only what was moved (#71)
- dev: `--dry-run` for npm, yarn, pnpm, pip and Gradle lists the items a
  real run would move and their size, instead of the whole cache
  directory; when nothing would move it prints no "Will clean" line (#71)
- `uninstall.sh` removes both launchd agents through `mac-ops uninstall`
  and `mac-ops monitor unsetup` (it used to unload and delete only the
  cleanup agent with its own `launchctl unload`, leaving the monitor agent
  running). Both run with `MAC_OPS_DRY_RUN=false`, so a `DryRun` setting
  (config or environment) does not leave the agents installed behind a
  success message; afterwards each agent's plist must be gone. When
  `bin/mac-ops` is missing, either command fails or a plist is still there,
  it names what was not removed and exits 1. `~/.mac-ops` is still kept (#68)
- `status`: an agent plist whose program exists but is not executable is
  reported as "points at a file that is not executable" instead of "a file
  that does not exist" (still BROKEN, same fix command) (#68)
- `install` / `monitor setup`: the plist's launchd log paths
  (`StandardOutPath`, `StandardErrorPath`) are under `MAC_OPS_HOME` instead
  of always `~/.mac-ops`, and a non-default `MAC_OPS_HOME` is passed to the
  agent (`EnvironmentVariables`), so scheduled runs use the same home as
  their launchd logs. With the default `MAC_OPS_HOME` the plist is
  byte-identical to before (#68)
- `install` / `monitor setup`: the program and home paths are written into
  the plist literally (XML-escaped, no `sed`), so `&`, `<`, `>`, `|` or a
  backslash in `MAC_OPS_HOME` no longer give wrong log paths, an invalid
  plist or an empty one. The plist is rendered to a temp file and checked
  with `plutil -lint` before the installed agent is unloaded or its plist
  replaced; an invalid render or a relative `MAC_OPS_HOME` is an error
  (exit 1) and leaves the installed agent as it was (#68)
- `analyze`: "System Temp Folders" (`/private/var/folders`) is measured
  once. Each user-owned directory and its user-owned children up to depth 3
  were all added, so the same blocks counted two or three times (or more)
  in "Total Reclaimable Space". APFS clone directories (`*.code_sign_clone`)
  are left out of the reclaimable figure and shown on their own line
  ("not reclaimable: shares blocks with the original") (#68)
- `help`: `monitor kill [M]` is described as what it does (lists, asks for a
  PID or `all`, sends SIGTERM); `runs [N]`, `-h`/`--help`, `-v`/`--version`,
  `restore --run=<run-id>` and `monitor show` are listed, and `monitor -h`
  is documented as the hourly view it is (#68)
- zombie, orphan: when the protected-process or user-ignore check is not
  loaded, no process is signalled, with the reason "protected process check
  unavailable" / "user ignore check unavailable"; before, zombie-killer sent
  SIGCHLD to protected and ignored parents and orphan-killer sent SIGTERM to
  ignored processes. orphan-killer under ERR_EXIT no longer stops at the
  first refused or dry-run candidate (#77)

## [1.5.1] - 2026-11-29

Internal restructuring and documentation. No change to what a run selects,
moves or deletes.

### Changed
- launchd handling for both agents lives behind one module
  (`lib/core/schedule.zsh`): install, remove, state. Output of `install`,
  `uninstall`, `monitor setup` / `unsetup` and `status` is unchanged (#61)
- The trash store is the only code that knows the index format, locking and
  run tagging; `restore --run` moved into it. Output and on-disk formats are
  unchanged (#61)

### Added
- Characterization tests that pin what each module selects, why it refuses,
  and what it counts, including the age thresholds (#61)
- README: what the default run moves and only reports, a command reference
  that says what each command changes, usage examples, and how to remove
  mac-ops (#62, #66)
- CHANGELOG entries for 1.1.0 to 1.4.2 (#62)

### Fixed
- Libraries are located through the script path, so an install path with
  non-ASCII characters works in the locale launchd gives scheduled runs (#61)

## [1.5.0] - 2026-11-28

Safety release: everything that deletes, moves or signals now defaults to the
safe choice, and failures are visible without repeating forever.

### Changed
- Modules: only cache, tmp, log and orphan-app (move to the mac-ops trash)
  are enabled by default; brew, dev, browser, docker, zombie and orphan are
  off until enabled. `Modules.<name>.Enabled` accepts only true/false
  (`yes`, `1`, `TRUE` never enable a module) (#52)
- Process modules report by default: orphan-killer sends SIGTERM only with
  `Action=term` and never SIGKILL; zombie-killer only sends SIGCHLD with
  `Action=sigchld`; both re-verify before signalling and never touch
  security software, protected processes or their own process tree
  (#43, #50)
- docker-cleanup reports by default; `Action=prune` prunes only old unused
  images and build cache, never containers or volumes (#50)
- orphan-app: settings/data locations (Application Support, Preferences,
  Containers, HTTPStorages, WebKit) are reported, not moved, unless
  `DataAction=trash`; nested and same-vendor bundle IDs count as installed;
  report-only when Spotlight is incomplete (#42, #50)
- tmp, log, cache, browser, dev: items in use, of running apps, recently
  used, sockets, security software and protected names are skipped;
  diagnostic reports are kept at least 30 days (#45)
- Settings: one registry with env > config.plist > default precedence and
  validation; CLI flags win; an unparsable config.plist aborts (#52)
- An item larger than `MaxSingleFileBytes` is skipped with a WARN naming
  the limit instead of an ERROR on every run (#56)
- Notifications: a failed run is notified (scheduled or manual), the same
  failure at most once per `Notify.FailureRepeatHours` (24); a successful
  run only with `Notify.OnSuccess` (#52, #56)

### Fixed
- Trash index: never rewritten without the lock, atomic writes, unique keys,
  reconcile and recovery of lost entries, control characters in names
  escaped (#44, #52)
- Trash index paths are untrusted: records pointing outside the trash, at a
  bookkeeping file (in any letter case) or through a symlink are never
  purged; restore refuses relative, `..` and protected destinations (#52, #56)
- Empty or unparsable `expire_after` no longer keeps an item forever; a
  trashed empty directory is no longer swept away before it can be
  restored (#52, #56)
- Restore never overwrites or nests into a destination that appeared (#52)
- A cache directory moved by another module first is a skip, not a run
  error (#56)
- Run lock with PID reuse detection; `status` shows the lock holder, a hung
  run, a failed or overdue scheduled run, run manifests and
  `restore --run` (#52)
- launchd: install writes the upgrade-safe path; a failed `launchctl load`
  is now an error (#44, #56)
- Nine system daemons (diskarbitrationd, configd, UserEventAgent, trustd,
  securityd, syslogd, notifyd, logd, powerd) are protected processes; the
  unread config/protected-processes.plist is removed (#56)
- cache-cleanup never moves ms-playwright-mcp (#56)

## [1.4.2] - 2026-11-28

### Fixed
- orphan-app: the bundle ID pattern lost its escaped dots and matched every
  name of four or more characters, so live settings folders under
  `~/Library/Application Support` of installed apps were moved to the trash
  as orphan app data (#40)

## [1.4.1] - 2026-03-02

Documentation only: README readability and consistency (#38).

## [1.4.0] - 2026-03-02

### Added
- `monitor setup` / `monitor unsetup` install a launchd agent that records a
  snapshot every 5 minutes; `monitor --hours` in the help text (#36)

## [1.3.1] - 2026-03-01

### Fixed
- Trash index writes are serialized during parallel module runs; trash
  expiry only removes paths inside the trash (#34)
- `[path]` ignore rules are applied by the cache, tmp, log, browser and dev
  modules (#34)
- Atomic lock file creation; quotes escaped in notifications; Docker size
  parsing (#34)

## [1.3.0] - 2026-03-01

### Added
- `~/.mac-ops/ignore` with `[bundle]`, `[process]` and `[path]` sections and
  glob patterns; `config/ignore.example`. In this release orphan-app applies
  `[bundle]` and `[path]`, zombie and orphan apply `[process]`; the other
  file modules apply `[path]` from 1.3.1 (#32)
- `monitor` command: CPU/memory dashboard with 7-day history (`monitor`,
  `monitor --hours`), `monitor top`, `monitor kill` (asks, then SIGTERM)
  and `monitor collect` (#32)

### Changed
- orphan-app also checks Homebrew casks and LaunchDaemons before calling an
  app removed, and keeps more vendors on its safelist (#32)
- browser and dev modules are disabled by default; dev skips Gradle items
  newer than 30 days (#32)

## [1.2.2] - 2026-02-12

### Changed
- Cache cleanup is more conservative: caches are moved after 30 days instead
  of 7, and caches used within 7 days instead of 3 are protected (#30)

## [1.2.1] - 2026-02-12

### Fixed
- `mac-ops version` shows the right version in a Homebrew install (#28)

## [1.2.0] - 2026-02-12

### Added
- Cache protection: caches of installed apps, running apps and caches used
  within `MAC_OPS_CACHE_RECENT_DAYS` are never cleaned (#26)

## [1.1.8] - 2026-02-10

Packaging only: the Homebrew formula moved to the `seunggabi/tap` tap, so
the install command is `brew install seunggabi/tap/mac-ops`; a release
workflow publishes tagged versions (#24).

## [1.1.7] - 2026-02-07

Documentation only: README restructured, a "Danger Process" section on
what bypasses the safety net (`run --force`, deleting the trash by hand),
and a demo GIF recorded from `demo/demo.tape` (#20, #22).

## [1.1.6] - 2026-02-07

### Fixed
- brew: a run where `brew cleanup` removed nothing no longer fails with a
  math expression error while counting removed items (#18)

## [1.1.5] - 2026-02-07

### Fixed
- `mac-ops version` reads the version from the latest git tag instead of
  a fixed string; 1.1.0 to 1.1.4 reported `1.0.0`. A Homebrew install still
  showed a wrong version until 1.2.1 (#13)

## [1.1.4] - 2026-02-07

### Changed
- All mac-ops directories (home, trash, metadata, logs) are owner-only
  (chmod 700); before, only the log directory was

## [1.1.3] - 2026-02-07

Documentation only: README links the Homebrew tap repository (#11).

## [1.1.2] - 2026-02-07

Packaging only: the formula is no longer kept in this repository; Homebrew
installs come from the `seunggabi/mac-ops` tap (repository
`seunggabi/homebrew-mac-ops`), updated by `scripts/deploy-brew.sh` (#7, #9).

## [1.1.1] - 2026-02-07

Packaging only: Homebrew formula and README updated to 1.1.0 (#5).

## [1.1.0] - 2026-02-07

### Added
- `run` ends with a before/after system report (disk and memory) with the
  cleanup summary, and the completion notification shows the disk usage
  change when there is one (#3)

## [1.0.0] - 2026-02-07

### Added
- CLI entry point (`bin/mac-ops`) with ERR_EXIT/PIPE_FAIL strict mode
- 10 cleanup modules: cache, tmp, log, zombie, orphan, orphan-app, brew, dev, docker, browser
- Disk space analyzer (`analyze` command)
- 72-hour trash retention system with restore capability
- 5-layer safety system: whitelist, blacklist, size guard, process protection, lock
- Protected paths and processes lists
- Parallel execution for file cleanup modules
- launchd agent for scheduled execution (hourly)
- crontab-based installation via install.sh
- Log rotation (5MB max, 7 files)
- Dry-run mode for safe preview
- plist-based configuration system
- macOS native notifications on completion
- 64 tests across 3 test suites (trash, safety, modules)

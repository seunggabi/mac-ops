# Project structure

Every file under `lib/`, `config/` and `tests/`. Back to the [README](../README.md).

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
│       ├── snapshot.zsh           # Disk/memory snapshot before and after a run
│       └── star.zsh               # One-time opt-in GitHub star offer after install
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

# Contributing to mac-ops

Thank you for your interest in contributing to mac-ops! This guide will help you get started with development and explain how to contribute effectively.

## Getting Started

1. **Clone the repo**
   ```bash
   git clone https://github.com/seunggabi/mac-ops.git   # or your fork
   cd mac-ops
   ```

2. **Run tests** to ensure everything works
   ```bash
   for f in tests/test-*.zsh; do
     case "${f:t}" in
       test-trash.zsh|test-modules.zsh|test-e2e.zsh|test-characterization-helpers.zsh) continue ;;
     esac
     HOME=$(mktemp -d) zsh "${f}" || break
   done
   ```
   Each file runs with a temporary `HOME`. `test-trash.zsh`, `test-modules.zsh` and `test-e2e.zsh` are CI-only: never run them on a machine where mac-ops is installed (see [Running Tests](#running-tests)).

3. **Try a dry run** to see the tool in action
   ```bash
   bin/mac-ops run --dry-run
   ```

All tests should pass before making changes.

## Development Setup

### Requirements
- macOS 13 or later
- zsh (default macOS shell)
- No external dependencies needed

### Why Minimal Dependencies?
mac-ops uses only macOS built-in tools to ensure:
- No package manager overhead (Homebrew not required for the tool itself)
- Reliability across different macOS configurations
- Fast execution with minimal startup time
- Maximum portability and system safety

The language is zsh because it ships with macOS: Python is no longer part of macOS, Go or Rust would need a build and a binary per architecture, and the macOS Bash (3.2) has no associative arrays.

## Project Structure

```
mac-ops/
├── bin/
│   └── mac-ops              # CLI entry point with strict mode (ERR_EXIT, PIPE_FAIL)
├── lib/
│   ├── core/                # Config, logging, lock, trash, safety, run lifecycle, dispatch
│   ├── modules/             # Cleanup modules (cache, tmp, log, zombie, etc.)
│   └── utils/               # Shared helpers (formatting, notifications, running-app and security checks)
├── config/
│   └── default.plist        # Default configuration for modules
├── launchd/                 # Scheduled execution setup
├── tests/                   # Test suites
└── README.md, LICENSE       # Documentation
```

### Key Directories

- **bin/**: Entry point handling CLI arguments, module discovery, and execution
- **lib/core/**: Configuration, logging, locking, the trash and its index, safety checks, run lifecycle and module dispatch
- **lib/modules/**: Individual cleanup modules (each handles one cleanup task)
- **lib/utils/**: Shared helpers: size formatting and colors, notifications, running-app detection, security keywords
- **Scheduling**: installing, removing and checking the launchd agents (`install`, `uninstall`, `monitor setup` / `unsetup`, the agent lines of `status`). This lives in `lib/core/schedule.zsh`; the agent templates are in `launchd/`
- **config/**: `default.plist` lists every setting with its default, as a template to copy to `~/.mac-ops/config.plist` (the defaults themselves live in the settings registry in `lib/core/config.zsh`); `ignore.example` is a template for `~/.mac-ops/ignore`
- **tests/**: Comprehensive test suites using custom assertions

## Coding Conventions

### Strict Shell Options
The entry point `bin/mac-ops` sets these options, and every library file is sourced into it:
```bash
setopt ERR_EXIT PIPE_FAIL
```
A command that fails outside a condition ends the run, and a failure anywhere in a pipe counts. Guard commands that may fail on purpose (`|| true`, or test them in an `if`).

**Module code runs without ERR_EXIT and the ZERR trap.** `bin/mac-ops` calls the module runner as `if ! mac_ops_run_modules ...`. zsh suspends ERR_EXIT and the ZERR trap for everything a condition runs, including the functions it calls, so a command that fails inside a module neither ends the run nor reaches the ZERR handler. PIPE_FAIL still applies. Modules must check their own errors:
- test the status of each command whose failure matters (`if ! cmd; then ...`, `cmd || return 1`), and
- return non-zero when the module failed; the runner logs it as one WARN and goes on with the other modules.

Do not count on ERR_EXIT to stop a module after a failed command.

### Variable Declaration
- All variables must be declared with `local` inside functions
- Declare `local` variables at the top of the function, never inside a loop: re-running `local name` on an already declared variable makes zsh print its value to stdout
- Global variables should be avoided when possible
- Use descriptive names in lowercase with underscores

### Naming Conventions
- **Public functions**: Prefix with `mac_ops_` (e.g., `mac_ops_trash_move`)
- **Private/internal functions**: Prefix with `_mac_ops_` (e.g., `_mac_ops_cache_manager_of`)
- **Module entry point**: named after the module file, e.g. `mac_ops_cache_cleanup` in `lib/modules/cache-cleanup.zsh`

### Logging
All log messages must use the centralized logging utilities:
- `mac_ops_log_info "message"` - Informational messages
- `mac_ops_log_warn "message"` - Warnings
- `mac_ops_log_error "message"` - Errors
- `mac_ops_log_debug "message"` - Debug information (if enabled)

### Comments and Messages
- All comments and user-facing messages must be in English
- Comments should explain the "why", not the "what"
- Use clear, concise language

### Code Style
- Use 2-space indentation
- Keep functions focused and reasonably sized
- Use meaningful variable names
- Avoid deep nesting where possible

## Adding a New Cleanup Module

Creating a new cleanup module is the primary way to extend mac-ops. Use an existing module of the same kind as the model (`log-cleanup.zsh` for files, `zombie-killer.zsh` for processes).

### The module contract

1. **Entry point**: one function in `lib/modules/<name>.zsh` (for example `mac_ops_my_cleanup`) that takes no arguments. Its return value is ignored; report problems through the log.
2. **Registration**:
   - `lib/core/dispatch.zsh`: a row in `MAC_OPS_MODULE_MAP` (CLI name to function) and in `MAC_OPS_MODULE_CONFIG_NAME` (CLI name to config name), and the CLI name in `MAC_OPS_FILE_MODULES` (run in parallel subshells) or `MAC_OPS_PROCESS_MODULES` (run one after another, after the file modules)
   - `lib/core/config.zsh`: a settings-registry row `MAC_OPS_MODULE_<CFG>_ENABLED|Modules.<cfg>.Enabled|<default>|enable`, plus one row per module setting. A new module that moves, deletes or signals anything should default to `false`
   - a `source` line in `bin/mac-ops` and in each test file that loads the modules
3. **Counters**: add to `MAC_OPS_CLEANED_COUNT` and `MAC_OPS_CLEANED_BYTES` for what you moved (process modules: `MAC_OPS_KILLED_COUNT`). `MAC_OPS_DATA_MOVED_COUNT` changes only through `mac_ops_trash_move`.
4. **Dry-run**: read `MAC_OPS_DRY_RUN`, or rely on `mac_ops_trash_move`, which only reports in dry-run. A dry-run must list exactly what a real run would act on.
5. **Errors**: `mac_ops_log_error`. Any ERROR line marks the run as failed and triggers the failure notification, so use `mac_ops_log_warn` for a skip that is expected (an item in use, an item over the size limit).
6. **Removal**: files leave their place only through `mac_ops_trash_move`, never `rm`, so they can be restored. It applies the protected-path, size, open-file and ignore checks.

### Settings and documentation

- Add the module's keys to `config/default.plist` and to the settings table in [docs/configuration.md](docs/configuration.md#settings-and-configplist) (`mac-ops config` prints every registry row with its effective value)
- Add the module to the module table and the "Available modules" lists in README.md and in the help text in `bin/mac-ops`
- Say in README.md what the module moves, what it skips, and what it never touches

### Tests

Add cases to `tests/test-modules.zsh` or a focused test file. Every scan root must point at a fixture (see "Test Safety" below).

## Testing

### Test Framework
There is no shared framework: each test file defines the small `assert_*` helpers it uses at its top (for example `assert_eq`, `assert_exit_code`, `assert_file_exists`, `assert_output_contains`) and exits non-zero when any assertion fails.

### Running Tests

Run every test file that is safe locally, each with a temporary `HOME` (in zsh):
```bash
for f in tests/test-*.zsh; do
  case "${f:t}" in
    test-trash.zsh|test-modules.zsh|test-e2e.zsh|test-characterization-helpers.zsh) continue ;;
  esac
  HOME=$(mktemp -d) zsh "${f}" || break
done
```
This covers the unit suites (`test-safety`, `test-module-safety`, `test-file-cleanup`, `test-orphan-killer`, `test-timeout`, `test-core-safety`), the characterization suites (`test-characterization-*.zsh`; `test-characterization-helpers.zsh` is sourced by them, not run) and the fix suites (`test-fixes-*.zsh`).

`test-trash.zsh`, `test-modules.zsh` and `test-e2e.zsh` are CI-only (see `.github/workflows/ci.yml`). Never run them on a machine where mac-ops is installed.

Run a specific unit test file:
```bash
HOME=$(mktemp -d) zsh tests/test-safety.zsh
```

### Test Safety
- Tests use temporary directories created with `mktemp -d`
- A test that runs a module must point every scan root at a fixture (`HOME`, `MAC_OPS_HOME`, `MAC_OPS_TMP_DIR`, `MAC_OPS_VAR_FOLDERS_DIR`, `MAC_OPS_AERIALS_SYSTEM_DIR`, ...) or stub the module. Roots outside `HOME`, such as `/private/var/folders`, are not covered by a temporary `HOME`; a module run against a real root performs a real cleanup
- Never run a test that does not do this on your own machine

### Writing Good Tests
- Use temporary directories for all file operations
- Test both success and failure paths
- Verify side effects (files deleted, logs generated)
- Test with dry-run mode enabled
- Add clear descriptive messages to assertions

## Pull Request Process

1. **Fork the repository** on GitHub

2. **Open an issue, then create a branch** named `<type>/#<issue>_<slug>`
   ```bash
   git checkout -b 'feat/#123_my-cleanup-module'
   ```

3. **Write tests first** (or alongside your code)
   - Add test cases to `tests/test-modules.zsh`
   - Ensure tests pass before submitting

4. **Ensure all tests pass**: run the unit tests as shown in [Running Tests](#running-tests); CI runs every test file on the pull request

5. **Make commits with clear messages**: `(#<issue>) <type>: <summary>` in the present tense, for example `(#123) feat: add my-cleanup module` (types: feat, fix, docs, refactor, chore)

6. **Submit a pull request** with:
   - Clear title describing what you've done
   - Description of the changes and why they're needed
   - `Closes #<issue>`
   - Confirmation that all tests pass

## Code of Conduct

We are committed to providing a welcoming and inspiring community for all. Please be:

- **Respectful**: Treat all community members with respect
- **Constructive**: Provide helpful feedback and suggestions
- **Inclusive**: Welcome diverse perspectives and backgrounds
- **Professional**: Keep discussions focused on the project and its goals

Unacceptable behavior (harassment, discrimination, etc.) will not be tolerated. Report concerns to the maintainers.

---

Thank you for contributing to mac-ops! Your help makes this tool better for everyone.

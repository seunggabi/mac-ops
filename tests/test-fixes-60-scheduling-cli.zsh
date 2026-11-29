#!/bin/zsh
# =============================================================================
# mac-ops: tests for the scheduling and CLI items of the #60 backlog
# Everything runs against a mktemp -d fixture: HOME and every MAC_OPS_* root
# are exported into it before anything is sourced, and the file aborts if
# HOME is still the real home directory. launchctl is always a shell
# function (or a PATH stub) that records its arguments; no real agent is
# loaded or unloaded, no cleaning command runs and no process is signalled.
# =============================================================================
setopt NO_ERR_EXIT NO_PIPE_FAIL

# --- Fixture (before sourcing anything) ---
TEST_TMPDIR=$(mktemp -d) || { print "[FAIL] mktemp -d failed"; exit 1; }
TEST_TMPDIR="${TEST_TMPDIR:A}"
if [[ -z "${TEST_TMPDIR}" || ! -d "${TEST_TMPDIR}" ]]; then
    print "[FAIL] cannot create fixture directory"
    exit 1
fi
_real_home=$(print -r -- ~"$(id -un)")
export HOME="${TEST_TMPDIR}/home"
export MAC_OPS_HOME="${HOME}/.mac-ops"
export MAC_OPS_TRASH_DIR="${MAC_OPS_HOME}/.trash"
export MAC_OPS_META_DIR="${MAC_OPS_HOME}/.metadata"
export MAC_OPS_LOG_DIR="${MAC_OPS_HOME}/.logs"
export MAC_OPS_LOCK_FILE="${MAC_OPS_HOME}/mac-ops.lock"
export MAC_OPS_CONFIG_FILE="${MAC_OPS_HOME}/config.plist"
export MAC_OPS_TMP_DIR="${TEST_TMPDIR}/scan-tmp"
export MAC_OPS_VAR_FOLDERS_DIR="${TEST_TMPDIR}/scan-var-folders"
export MAC_OPS_SCHEDULED=false MAC_OPS_DRY_RUN=false
if [[ "${HOME}" == "${_real_home}" || "${HOME}" != "${TEST_TMPDIR}/"* ]]; then
    print "[FAIL] HOME is not inside the fixture (${HOME}); aborting"
    exit 1
fi
mkdir -p "${HOME}" "${MAC_OPS_HOME}" "${MAC_OPS_TMP_DIR}" "${MAC_OPS_VAR_FOLDERS_DIR}"

# --- Test framework ---
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_TOTAL=0

assert_eq() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" == "$2" ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (expected: '$2', got: '$1')"
    fi
}

assert_output_contains() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" == *"$2"* ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (output does not contain: '$2')"
        print -r -- "$1" | sed 's/^/         | /' | head -20
    fi
}

assert_output_not_contains() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" != *"$2"* ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (output contains: '$2')"
    fi
}

# --- Project root ---
MAC_OPS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

print "=== mac-ops #60 scheduling and CLI tests ==="
print ""

# =============================================================================
# Item 1: the placeholders are substituted in one pass. A program path that
# literally contains REPLACEME_MAC_OPS_HOME (or a home that contains
# REPLACEME_MAC_OPS_BIN) is written unchanged.
# =============================================================================
test_render_one_pass() {
    print "[TEST] test_render_one_pass"
    local fx="${TEST_TMPDIR}/renderfx" out bin home
    mkdir -p "${fx}"
    bin="${fx}/REPLACEME_MAC_OPS_HOME/bin/mac-ops"
    home="${fx}/REPLACEME_MAC_OPS_BIN/ops"
    out=$(HOME="${fx}" zsh -f -c '
        source "$1/lib/core/schedule.zsh"
        _mac_ops_schedule_render "$1/launchd/com.mac-ops.cleanup.plist" "$2" "$3" "$4/out.plist" || print RENDER_FAILED
    ' _ "${MAC_OPS_ROOT}" "${bin}" "${home}" "${fx}" 2>&1)
    assert_output_not_contains "${out}" "RENDER_FAILED" "render succeeds"
    assert_eq "$(plutil -extract ProgramArguments.0 raw -o - "${fx}/out.plist" 2>&1)" "${bin}" "program path with REPLACEME_MAC_OPS_HOME written unchanged"
    assert_eq "$(plutil -extract StandardOutPath raw -o - "${fx}/out.plist" 2>&1)" "${home}/.logs/launchd-stdout.log" "home with REPLACEME_MAC_OPS_BIN written unchanged"
    assert_eq "$(plutil -extract EnvironmentVariables.MAC_OPS_HOME raw -o - "${fx}/out.plist" 2>&1)" "${home}" "agent home written unchanged"
    rm -rf -- "${fx}"
}
test_render_one_pass

# =============================================================================
# Harness for mac_ops_schedule_install / _remove.
# Usage: _sched_fx <home> <zsh code>
# Runs <code> in a child zsh -f with HOME=<home>, TMPDIR=<home>/tmp and
# config, logger and schedule sourced. launchctl is a stateful function:
# load marks the label (plist file name without .plist) loaded in
# <home>/lctl, unload clears it, list <label> tests it; every call is
# appended to <home>/launchctl.log. LCTL_LOAD_FAIL=always makes every load
# print "Load failed" (exit 0, as the real one does), =once only the first;
# LCTL_UNLOAD_NOOP=1 makes unload leave the label loaded.
# _sched_old <home> <agent> puts an "OLD" plist in place and marks it loaded.
# =============================================================================
_sched_fx() {
    mkdir -p "$1/tmp" "$1/lctl"
    HOME="$1" TMPDIR="$1/tmp" zsh -f -c '
        MAC_OPS_ROOT="$1"
        unset MAC_OPS_HOME MAC_OPS_LOG_DIR
        export MAC_OPS_DRY_RUN=false
        launchctl() {
            local st="${HOME}/lctl" name="${${2:-}:t}"
            name="${name%.plist}"
            print -r -- "launchctl $*" >> "${HOME}/launchctl.log"
            case "$1" in
                load)
                    if [[ "${LCTL_LOAD_FAIL:-}" == always || ( "${LCTL_LOAD_FAIL:-}" == once && ! -e "${st}/.failed-once" ) ]]; then
                        : > "${st}/.failed-once"
                        print -r -- "Load failed: 5: Input/output error" >&2
                        return 0
                    fi
                    : > "${st}/${name}" ;;
                unload)
                    [[ -n "${LCTL_UNLOAD_NOOP:-}" ]] && return 0
                    command rm -f -- "${st}/${name}" ;;
                list)
                    [[ -e "${st}/$2" ]] ;;
            esac
        }
        [[ "$(whence -w launchctl)" == "launchctl: function" ]] || { print REAL_LAUNCHCTL; exit 9; }
        source "${MAC_OPS_ROOT}/lib/core/config.zsh"; source "${MAC_OPS_ROOT}/lib/core/logger.zsh"
        source "${MAC_OPS_ROOT}/lib/core/schedule.zsh"
        eval "$2"
    ' _ "${MAC_OPS_ROOT}" "$2" 2>&1
}
_sched_old() {
    mkdir -p "$1/Library/LaunchAgents" "$1/lctl"
    print -r -- "OLD" > "$1/Library/LaunchAgents/com.mac-ops.$2.plist"
    : > "$1/lctl/com.mac-ops.$2"
}

# =============================================================================
# Item 9 (minor): an interrupt during install removes the render temp file.
# No real signal is sent: the launchctl stub records the traps that are set
# while the old agent is unloaded, and the traps must be gone afterwards.
# =============================================================================
test_install_interrupt_trap() {
    print "[TEST] test_install_interrupt_trap"
    local fx="${TEST_TMPDIR}/trapfx" out
    _sched_old "${fx}" cleanup
    out=$(_sched_fx "${fx}" '
        functions[_real_lctl]="${functions[launchctl]}"
        launchctl() { [[ "$1" == unload ]] && trap > "${HOME}/traps"; _real_lctl "$@"; }
        mac_ops_schedule_install cleanup && print INSTALLED
        print -r -- "AFTER:$(trap)"
    ')
    assert_output_contains "${out}" "INSTALLED" "install succeeds"
    out=$(cat "${fx}/traps" 2>/dev/null)
    local sig
    for sig in INT TERM HUP; do
        assert_output_contains "$(print -r -- "${out}" | grep -E " (SIG)?${sig}\$")" "rm -f --" "during install: ${sig} trap removes the temp file"
    done
    assert_eq "$(_sched_fx "${fx}" 'mac_ops_schedule_install cleanup >/dev/null 2>&1; trap')" "" "after install: no trap left behind (local traps)"
    assert_eq "$(print -l "${fx}/tmp"/*(ND) | grep -c .)" "0" "no temp file left"
    rm -rf -- "${fx}"
}
test_install_interrupt_trap

# =============================================================================
# Item 2: the new plist is written beside the destination and renamed into
# place, so a plist that cannot be written in place (mode 0444) no longer
# leaves the agent unloaded; a temp file that cannot be created changes
# nothing; a failed rename loads the previous agent again.
# =============================================================================
test_install_write_beside() {
    print "[TEST] test_install_write_beside"
    local fx="${TEST_TMPDIR}/besidefx" out la p
    # (a) existing plist is read-only, its directory is writable
    la="${fx}/a/Library/LaunchAgents"; p="${la}/com.mac-ops.cleanup.plist"
    _sched_old "${fx}/a" cleanup
    chmod 444 "${p}"
    out=$(_sched_fx "${fx}/a" 'mac_ops_schedule_install cleanup && print INSTALLED')
    assert_output_contains "${out}" "INSTALLED" "read-only old plist: install succeeds"
    assert_eq "$(plutil -lint -s "${p}" >/dev/null 2>&1 && print valid)" "valid" "read-only old plist: replaced by the rendered plist"
    assert_eq "$([[ -e "${fx}/a/lctl/com.mac-ops.cleanup" ]] && print loaded)" "loaded" "read-only old plist: agent loaded"
    assert_eq "$(stat -f %Lp "${p}")" "644" "new plist has mode 644"
    assert_eq "$(print -l "${la}"/.*(N) | grep -c .)" "0" "read-only old plist: no temp file left beside it"
    # The temp file is created beside the destination, never under TMPDIR
    out=$(_sched_fx "${fx}/a" '
        mktemp() { print -r -- "MKTEMP $*" >> "${HOME}/mktemp.log"; command mktemp "$@"; }
        mac_ops_schedule_install cleanup >/dev/null 2>&1')
    assert_output_contains "$(cat "${fx}/a/mktemp.log" 2>/dev/null)" "MKTEMP ${la}/.com.mac-ops.cleanup.plist.new." "temp plist is created in the LaunchAgents directory"
    assert_output_not_contains "$(cat "${fx}/a/mktemp.log" 2>/dev/null)" "MKTEMP ${fx}/a/tmp/" "temp plist is not created under TMPDIR"

    # (b) no temp file can be created beside the destination: nothing changes
    la="${fx}/b/Library/LaunchAgents"; p="${la}/com.mac-ops.cleanup.plist"
    _sched_old "${fx}/b" cleanup
    chmod 555 "${la}"
    out=$(_sched_fx "${fx}/b" 'mac_ops_schedule_install cleanup && print INSTALLED')
    chmod 755 "${la}"
    assert_output_not_contains "${out}" "INSTALLED" "no temp file: install fails"
    assert_output_contains "${out}" "not changed" "no temp file: says nothing was changed"
    assert_eq "$(cat "${p}")" "OLD" "no temp file: old plist unchanged"
    assert_eq "$([[ -e "${fx}/b/lctl/com.mac-ops.cleanup" ]] && print loaded)" "loaded" "no temp file: old agent still loaded"
    assert_eq "$(cat "${fx}/b/launchctl.log" 2>/dev/null)" "" "no temp file: no launchctl call"

    # (c) the rename fails: the old plist is loaded again
    la="${fx}/c/Library/LaunchAgents"; p="${la}/com.mac-ops.cleanup.plist"
    _sched_old "${fx}/c" cleanup
    out=$(_sched_fx "${fx}/c" 'mv() { return 1; }; mac_ops_schedule_install cleanup && print INSTALLED')
    assert_output_not_contains "${out}" "INSTALLED" "rename fails: install fails"
    assert_output_contains "${out}" "previous agent was loaded again" "rename fails: says the previous agent runs"
    assert_eq "$(cat "${p}")" "OLD" "rename fails: old plist unchanged"
    assert_eq "$([[ -e "${fx}/c/lctl/com.mac-ops.cleanup" ]] && print loaded)" "loaded" "rename fails: old agent loaded again"
    assert_eq "$(print -l "${la}"/.*(N) | grep -c .)" "0" "rename fails: no temp file left"

    # (d) under ERR_EXIT (as bin/mac-ops runs): fresh install and reinstall
    _sched_old "${fx}/d" cleanup
    out=$(_sched_fx "${fx}/d" 'setopt ERR_EXIT PIPE_FAIL; mac_ops_schedule_install cleanup; mac_ops_schedule_install monitor; mac_ops_schedule_install monitor; print ALL-INSTALLED')
    assert_output_contains "${out}" "ALL-INSTALLED" "ERR_EXIT: reinstall and fresh install return 0"
    rm -rf -- "${fx}"
}
test_install_write_beside

# =============================================================================
# Item 4a: a plist that launchctl does not load is not left installed. A
# reinstall puts the previous plist back and loads it again; a first
# install removes the new plist.
# =============================================================================
test_install_load_failure() {
    print "[TEST] test_install_load_failure"
    local fx="${TEST_TMPDIR}/loadfx" out la p
    # (a) first install, load fails
    la="${fx}/a/Library/LaunchAgents"; p="${la}/com.mac-ops.cleanup.plist"
    out=$(LCTL_LOAD_FAIL=always _sched_fx "${fx}/a" 'mac_ops_schedule_install cleanup && print INSTALLED')
    assert_output_not_contains "${out}" "INSTALLED" "first install, load fails: install fails"
    assert_output_contains "${out}" "the new plist was removed, the agent is NOT installed" "first install, load fails: says the plist was removed"
    assert_eq "$([[ -e "${p}" ]] && print present)" "" "first install, load fails: no plist left in LaunchAgents"
    assert_eq "$(print -l "${la}"/.*(N) | grep -c .)" "0" "first install, load fails: no temp file left"

    # (b) reinstall, the new plist does not load, the previous one does
    la="${fx}/b/Library/LaunchAgents"; p="${la}/com.mac-ops.cleanup.plist"
    _sched_old "${fx}/b" cleanup
    out=$(LCTL_LOAD_FAIL=once _sched_fx "${fx}/b" 'mac_ops_schedule_install cleanup && print INSTALLED')
    assert_output_not_contains "${out}" "INSTALLED" "reinstall, load fails: install fails"
    assert_output_contains "${out}" "the previous plist was put back and loaded again" "reinstall, load fails: says the previous agent runs"
    assert_eq "$(cat "${p}")" "OLD" "reinstall, load fails: previous plist back in place"
    assert_eq "$([[ -e "${fx}/b/lctl/com.mac-ops.cleanup" ]] && print loaded)" "loaded" "reinstall, load fails: previous agent loaded"
    assert_eq "$(print -l "${la}"/.*(N) | grep -c .)" "0" "reinstall, load fails: no temp file left"

    # (c) reinstall, neither plist loads
    la="${fx}/c/Library/LaunchAgents"; p="${la}/com.mac-ops.cleanup.plist"
    _sched_old "${fx}/c" cleanup
    out=$(LCTL_LOAD_FAIL=always _sched_fx "${fx}/c" 'mac_ops_schedule_install cleanup && print INSTALLED')
    assert_output_contains "${out}" "could not be loaded again; the agent is NOT running" "reinstall, nothing loads: says the agent is not running"
    assert_eq "$(cat "${p}")" "OLD" "reinstall, nothing loads: previous plist back in place"
    assert_eq "$(print -l "${la}"/.*(N) | grep -c .)" "0" "reinstall, nothing loads: no temp file left"

    # (c2) the new plist does not load and the previous one cannot be moved
    #      back: its copy is kept and named
    la="${fx}/c2/Library/LaunchAgents"
    _sched_old "${fx}/c2" cleanup
    out=$(LCTL_LOAD_FAIL=once _sched_fx "${fx}/c2" '
        mv() { [[ "${@[-2]}" == *.prev.* ]] && return 1; command mv "$@"; }
        mac_ops_schedule_install cleanup; print -r -- "rc=$?"')
    assert_output_contains "${out}" "rc=1" "previous plist cannot be put back: install fails"
    local copy=("${la}"/.com.mac-ops.cleanup.plist.prev.*(N))
    assert_eq "${#copy[@]}" "1" "previous plist cannot be put back: its copy is kept"
    assert_eq "$(cat "${copy[1]}" 2>/dev/null)" "OLD" "previous plist cannot be put back: the copy holds the previous plist"
    assert_output_contains "${out}" "A copy of the previous plist is kept at ${copy[1]}" "previous plist cannot be put back: ERROR names the copy"

    # (d) success removes the copy of the previous plist
    la="${fx}/d/Library/LaunchAgents"
    _sched_old "${fx}/d" cleanup
    out=$(_sched_fx "${fx}/d" 'mac_ops_schedule_install cleanup && print INSTALLED')
    assert_output_contains "${out}" "INSTALLED" "reinstall: succeeds"
    assert_eq "$(print -l "${la}"/.*(N) | grep -c .)" "0" "reinstall: copy of the previous plist removed"
    rm -rf -- "${fx}"
}
test_install_load_failure

# =============================================================================
# Item 4b: uninstall and monitor unsetup fail when the label is still loaded
# after launchctl unload, and keep the plist; uninstall.sh relies on their
# exit status. The two command functions are extracted from bin/mac-ops and
# run under ERR_EXIT (as bin/mac-ops does).
# =============================================================================
test_remove_still_loaded() {
    print "[TEST] test_remove_still_loaded"
    local fx="${TEST_TMPDIR}/removefx" out agent p cmd
    local extract='source <(sed -n -e "/^_mac_ops_cmd_uninstall() {/,/^}/p" -e "/^_mac_ops_cmd_monitor() {/,/^}/p" "${MAC_OPS_ROOT}/bin/mac-ops")
        mac_ops_init_dirs() { :; }; mac_ops_load_config() { :; }
        setopt ERR_EXIT'
    for agent in cleanup monitor; do
        cmd="_mac_ops_cmd_uninstall"; [[ "${agent}" == monitor ]] && cmd="_mac_ops_cmd_monitor unsetup"
        p="${fx}/${agent}-noop/Library/LaunchAgents/com.mac-ops.${agent}.plist"
        _sched_old "${fx}/${agent}-noop" "${agent}"
        out=$(LCTL_UNLOAD_NOOP=1 _sched_fx "${fx}/${agent}-noop" "${extract}
            ${cmd}; print REMOVED")
        assert_output_not_contains "${out}" "REMOVED" "${agent}, label stays loaded: command exits non-zero"
        assert_output_contains "${out}" "did not unload com.mac-ops.${agent}; it is still loaded" "${agent}, label stays loaded: says so"
        assert_eq "$(cat "${p}" 2>/dev/null)" "OLD" "${agent}, label stays loaded: plist kept for a retry"

        p="${fx}/${agent}-ok/Library/LaunchAgents/com.mac-ops.${agent}.plist"
        _sched_old "${fx}/${agent}-ok" "${agent}"
        out=$(_sched_fx "${fx}/${agent}-ok" "${extract}
            ${cmd}; print REMOVED")
        assert_output_contains "${out}" "REMOVED" "${agent}, unloaded: command exits 0"
        assert_eq "$([[ -e "${p}" ]] && print present)" "" "${agent}, unloaded: plist deleted"
        assert_eq "$([[ -e "${fx}/${agent}-ok/lctl/com.mac-ops.${agent}" ]] && print loaded)" "" "${agent}, unloaded: label not loaded"
    done
    rm -rf -- "${fx}"
}
test_remove_still_loaded

# =============================================================================
# Item 3: a program path that is a directory passes -x but cannot run: it is
# BROKEN with program_problem=directory, and status says so
# =============================================================================
test_program_is_directory() {
    print "[TEST] test_program_is_directory"
    local fx="${TEST_TMPDIR}/dirfx" out prog="${TEST_TMPDIR}/dirfx/bin/mac-ops"
    mkdir -p "${fx}/agents" "${prog}"
    sed -e "s|REPLACEME_MAC_OPS_BIN|${prog}|g" -e "s|REPLACEME_MAC_OPS_HOME|${fx}/ops|g" \
        "${MAC_OPS_ROOT}/launchd/com.mac-ops.cleanup.plist" > "${fx}/agents/com.mac-ops.cleanup.plist"
    out=$(zsh -f -c '
        setopt ERR_EXIT
        source "$1/lib/core/schedule.zsh"
        mac_ops_schedule_state cleanup "$2" program
        print -r -- "${MAC_OPS_SCHEDULE[program_state]}:${MAC_OPS_SCHEDULE[program_problem]}"
        source <(sed -n -e "/^_mac_ops_report_agents() {/,/^}/p" "$1/bin/mac-ops")
        _mac_ops_report_agents "$2"
    ' _ "${MAC_OPS_ROOT}" "${fx}/agents" 2>&1)
    assert_output_contains "${out}" "BROKEN:directory" "directory program: BROKEN, directory"
    assert_output_contains "${out}" "com.mac-ops.cleanup: BROKEN - plist points at a directory, not an executable file:
  ${prog}" "directory program: status says it is a directory"
    assert_output_not_contains "${out}" ": OK ->" "directory program: not reported OK"
    rm -rf -- "${fx}"
}
test_program_is_directory

# =============================================================================
# Item 5: the launchd stdout/stderr logs are rotated by the existing runs
# (cleanup: a scheduled run, monitor: monitor collect): above the size cap
# the file becomes <file>.1 (replacing the previous one) and launchd
# creates a new file at the next spawn. Only those four fixed names under
# $MAC_OPS_HOME/.logs are touched; symlinks are left alone.
# =============================================================================
test_rotate_launchd_logs() {
    print "[TEST] test_rotate_launchd_logs"
    local fx="${TEST_TMPDIR}/rotfx" out logs="${TEST_TMPDIR}/rotfx/ops/.logs"
    mkdir -p "${logs}"
    head -c 2000 /dev/zero > "${logs}/launchd-stdout.log"
    print -r -- "old-previous" > "${logs}/launchd-stdout.log.1"
    print -r -- "small" > "${logs}/launchd-stderr.log"
    head -c 2000 /dev/zero > "${logs}/monitor-stdout.log"
    head -c 2000 /dev/zero > "${fx}/target"
    ln -s "${fx}/target" "${logs}/monitor-stderr.log"
    head -c 2000 /dev/zero > "${logs}/other.log"
    out=$(MAC_OPS_HOME="${fx}/ops" MAC_OPS_LOG_MAX_SIZE=1000 zsh -f -c '
        setopt ERR_EXIT PIPE_FAIL
        source "$1/lib/core/schedule.zsh"
        mac_ops_schedule_rotate_logs cleanup
        print CLEANUP-DONE
    ' _ "${MAC_OPS_ROOT}" 2>&1)
    assert_output_contains "${out}" "CLEANUP-DONE" "cleanup: rotation returns 0 under ERR_EXIT"
    assert_eq "$([[ -e "${logs}/launchd-stdout.log" ]] && print present)" "" "cleanup: oversized stdout log moved away"
    assert_eq "$(stat -f %z "${logs}/launchd-stdout.log.1")" "2000" "cleanup: it is now launchd-stdout.log.1 (previous .1 replaced)"
    assert_eq "$(cat "${logs}/launchd-stderr.log")" "small" "cleanup: small stderr log untouched"
    assert_eq "$(stat -f %z "${logs}/monitor-stdout.log")" "2000" "cleanup: monitor logs not touched by the cleanup rotation"
    assert_eq "$(stat -f %z "${logs}/other.log")" "2000" "cleanup: other files untouched"
    out=$(MAC_OPS_HOME="${fx}/ops" MAC_OPS_LOG_MAX_SIZE=1000 zsh -f -c '
        setopt ERR_EXIT PIPE_FAIL
        source "$1/lib/core/schedule.zsh"
        mac_ops_schedule_rotate_logs monitor
        print MONITOR-DONE
    ' _ "${MAC_OPS_ROOT}" 2>&1)
    assert_output_contains "${out}" "MONITOR-DONE" "monitor: rotation returns 0 under ERR_EXIT"
    assert_eq "$(stat -f %z "${logs}/monitor-stdout.log.1")" "2000" "monitor: oversized stdout log rotated"
    assert_eq "$([[ -L "${logs}/monitor-stderr.log" && ! -e "${logs}/monitor-stderr.log.1" ]] && print kept)" "kept" "monitor: symlinked log left alone"
    # Missing directory: nothing to do, still 0
    out=$(MAC_OPS_HOME="${fx}/none" zsh -f -c 'setopt ERR_EXIT; source "$1/lib/core/schedule.zsh"; mac_ops_schedule_rotate_logs cleanup; print NONE-DONE' _ "${MAC_OPS_ROOT}" 2>&1)
    assert_output_contains "${out}" "NONE-DONE" "no log directory: returns 0"
    # Call sites: a scheduled run and monitor collect
    out=$(sed -n '/^_mac_ops_cmd_run() {/,/^}/p' "${MAC_OPS_ROOT}/bin/mac-ops")
    assert_output_contains "${out}" 'if [[ "${MAC_OPS_SCHEDULED}" == "true" ]]; then
    mac_ops_schedule_rotate_logs cleanup || true' "run: a scheduled run rotates the cleanup agent logs"
    out=$(sed -n '/^_mac_ops_cmd_monitor() {/,/^}/p' "${MAC_OPS_ROOT}/bin/mac-ops")
    assert_output_contains "${out}" 'mac_ops_schedule_rotate_logs monitor || true' "monitor collect rotates the monitor agent logs"
    rm -rf -- "${fx}"
}
test_rotate_launchd_logs

# =============================================================================
# Item 6: the Full Disk Access hint names the program the plist runs and the
# interpreter from its #! line, since for a launchd-started script TCC checks
# the interpreter, not the script path (measured on macOS 27, #103). _mac_ops_cmd_install is extracted from
# bin/mac-ops; mac_ops_schedule_install is a stub that sets the program.
# =============================================================================
test_install_fda_hint() {
    print "[TEST] test_install_fda_hint"
    local fx="${TEST_TMPDIR}/fdafx" out prog kind
    mkdir -p "${fx}"
    print '#!/bin/zsh' > "${fx}/zsh-script"
    print '#!/usr/bin/env bash' > "${fx}/env-script"
    printf '\xcf\xfa\xed\xfe binary' > "${fx}/binary"
    for kind in zsh-script env-script binary; do
        prog="${fx}/${kind}"
        out=$(FDA_PROG="${prog}" zsh -f -c '
            setopt ERR_EXIT
            source "$1/lib/core/schedule.zsh"
            mac_ops_log_info() { print -r -- "[INFO] $*"; }
            mac_ops_schedule_install() { MAC_OPS_SCHEDULE[program]="${FDA_PROG}"; MAC_OPS_SCHEDULE[plist]=/fx/x.plist; return 0; }
            source <(sed -n -e "/^_mac_ops_cmd_install() {/,/^}/p" "$1/bin/mac-ops")
            MAC_OPS_DRY_RUN=false
            _mac_ops_cmd_install
        ' _ "${MAC_OPS_ROOT}" 2>&1)
        assert_output_contains "${out}" "   ${prog}" "${kind}: hint names the program path"
        case "${kind}" in
            zsh-script)
                assert_output_contains "${out}" "   /bin/zsh" "zsh script: hint also names /bin/zsh"
                assert_output_contains "${out}" "interpreter" "zsh script: says why the interpreter is named" ;;
            env-script)
                assert_output_contains "${out}" "   /usr/bin/env" "env script: hint names the #! program as written" ;;
            binary)
                assert_output_not_contains "${out}" "interpreter" "binary: no interpreter line" ;;
        esac
    done
    rm -rf -- "${fx}"
}
test_install_fda_hint

# =============================================================================
# Item 7: argument parsing. _mac_ops_main (and the helper it uses) is
# extracted from bin/mac-ops into a child zsh under ERR_EXIT; every command
# function is a stub that prints its name and arguments, so no command runs.
# Usage: _parse <args...>  -> "<output>|rc=<rc>"
# =============================================================================
_parse() {
    zsh -f -c '
        setopt ERR_EXIT PIPE_FAIL
        typeset -gA MAC_OPS_CLI_OVERRIDES
        MAC_OPS_DRY_RUN=false MAC_OPS_SCHEDULED=false
        for f in run analyze monitor status restore runs list_trash purge install uninstall config; do
            functions[_mac_ops_cmd_${f}]="print -r -- \"CMD ${f} [\$*] dry=\${MAC_OPS_DRY_RUN} sched=\${MAC_OPS_SCHEDULED}\""
        done
        _mac_ops_agent_bin_path() { print -r -- "CMD agent-bin-path [$*]"; }
        _mac_ops_show_help() { print HELP; }
        _mac_ops_show_version() { print VERSION; }
        source <(sed -n -e "/^_mac_ops_claim_command() {/,/^}/p" -e "/^_mac_ops_main() {/,/^}/p" "$1/bin/mac-ops")
        shift
        _mac_ops_main "$@"
    ' _ "${MAC_OPS_ROOT}" "$@" 2>&1
    print -r -- "|rc=$?"
}

test_cli_parsing() {
    print "[TEST] test_cli_parsing"
    local out
    # Help wins wherever it is given
    for args in "restore -h" "restore --help" "status help" "-h monitor" "monitor --help" "runs 5 --help" "status runs --help"; do
        out=$(_parse ${=args})
        assert_eq "${out}" "HELP
|rc=0" "'${args}': prints help, runs nothing"
    done
    # Several command words: an error naming both, nothing runs
    for args in "status runs" "analyze purge" "list-trash run" "status -v" "restore /x status"; do
        out=$(_parse ${=args})
        assert_output_contains "${out}" "[ERROR] More than one command" "'${args}': refused"
        assert_output_not_contains "${out}" "CMD " "'${args}': no command runs"
        assert_output_contains "${out}" "|rc=1" "'${args}': exits 1"
    done
    # What the agents and documented usage depend on still parses
    assert_eq "$(_parse run --scheduled)" "CMD run [] dry=false sched=true
|rc=0" "run --scheduled (cleanup agent)"
    assert_eq "$(_parse monitor collect)" "CMD monitor [collect] dry=false sched=false
|rc=0" "monitor collect (monitor agent)"
    assert_eq "$(_parse monitor -h)" "CMD monitor [-h] dry=false sched=false
|rc=0" "monitor -h is the hourly view"
    assert_eq "$(_parse monitor setup --dry-run)" "CMD monitor [setup] dry=true sched=false
|rc=0" "monitor setup --dry-run"
    assert_eq "$(_parse --dry-run run)" "CMD run [] dry=true sched=false
|rc=0" "--dry-run run"
    assert_eq "$(_parse)" "CMD run [] dry=false sched=false
|rc=0" "no argument runs run"
    assert_eq "$(_parse restore /a/b --dry-run)" "CMD restore [/a/b ] dry=true sched=false
|rc=0" "restore <path> --dry-run"
    assert_eq "$(_parse restore --run 20261128T101500-1)" "CMD restore [ 20261128T101500-1] dry=false sched=false
|rc=0" "restore --run <id>"
    assert_eq "$(_parse runs 5)" "CMD runs [5] dry=false sched=false
|rc=0" "runs 5"
    assert_eq "$(_parse -v)" "VERSION
|rc=0" "-v prints the version"
    assert_eq "$(_parse version)" "VERSION
|rc=0" "version prints the version"
}
test_cli_parsing

# =============================================================================
# Item 8: help and README say that purge deletes only expired items and that
# no command empties the whole trash (documentation only, no new command)
# =============================================================================
test_purge_documented() {
    print "[TEST] test_purge_documented"
    local out
    out=$(HOME="${TEST_TMPDIR}/home" zsh "${MAC_OPS_ROOT}/bin/mac-ops" help </dev/null 2>&1)
    # #89 added purge --all; plain purge is still documented as expired-only
    assert_output_contains "${out}" "purge            Delete expired trash items now (only items past
                   their expiry)" "help: purge removes only expired items"
    out=$(cat "${MAC_OPS_ROOT}/README.md")
    assert_output_contains "${out}" '`purge` deletes only items whose expiry has passed' "README: says purge deletes only expired items"
}
test_purge_documented

# --- Teardown ---
rm -rf -- "${TEST_TMPDIR}"

# --- Result summary ---
print ""
print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="

if [[ ${TESTS_FAILED} -gt 0 ]]; then
    exit 1
fi
exit 0

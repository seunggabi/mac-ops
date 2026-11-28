#!/bin/zsh
# =============================================================================
# mac-ops: tests for the isolated follow-up fixes of #68 (refs #60)
# Everything runs against a mktemp -d fixture: HOME and every MAC_OPS_* root
# are exported into it before anything is sourced, and the file aborts if
# HOME is still the real home directory. launchctl, crontab, ps and kill are
# shell functions or PATH stubs; no real agent is touched, no real process is
# listed or signalled, and no cleaning command runs.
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

print "=== mac-ops #68 follow-up fix tests ==="
print ""

# =============================================================================
# Fix 6: run --dry-run while another run holds the lock
# _mac_ops_cmd_run is extracted from bin/mac-ops into a child zsh (ERR_EXIT,
# real lock.zsh and run.zsh). The lock is held by this test shell's PID.
# Everything after the lock step is a tripwire.
# =============================================================================
test_dry_run_lock_held() {
    print "[TEST] test_dry_run_lock_held"
    local fx="${TEST_TMPDIR}/lockfx" mode rc out err lock before dry sched
    for mode in interactive-dry scheduled-dry interactive-real; do
        rm -rf -- "${fx}"
        mkdir -p "${fx}/ops/.tmp" "${fx}/ops/.logs"
        lock="${fx}/ops/mac-ops.lock"
        zsh -f -c '
            MAC_OPS_ROOT="$1"
            source "${MAC_OPS_ROOT}/lib/core/lock.zsh"
            _mac_ops_lock_pid_start "$2" && print -r -- "$2 ${REPLY}" > "$3"
        ' _ "${MAC_OPS_ROOT}" "$$" "${lock}"
        touch -t "$(date -v-10M +%Y%m%d%H%M.%S)" "${lock}"
        before=$(cat "${lock}")
        dry=true sched=false
        case "${mode}" in
            scheduled-dry) sched=true ;;
            interactive-real) dry=false ;;
        esac
        MAC_OPS_HOME="${fx}/ops" MAC_OPS_LOG_DIR="${fx}/ops/.logs" MAC_OPS_LOCK_FILE="${lock}" \
        MAC_OPS_TRASH_DIR="${fx}/ops/.trash" MAC_OPS_META_DIR="${fx}/ops/.metadata" \
        MAC_OPS_DRY_RUN="${dry}" MAC_OPS_SCHEDULED="${sched}" \
        zsh -f -c '
            setopt ERR_EXIT PIPE_FAIL
            MAC_OPS_ROOT="$1"
            launchctl() { return 1; }
            for f in core/config core/logger core/lock core/schedule core/run core/trash; do source "${MAC_OPS_ROOT}/lib/${f}.zsh"; done
            source <(sed -n -e "/^_mac_ops_cmd_run() {/,/^}/p" "${MAC_OPS_ROOT}/bin/mac-ops")
            trip() { print -r -- "TRIPWIRE $1"; exit 97; }
            mac_ops_load_config() { return 0; }
            mac_ops_log_rotate() { return 0; }
            mac_ops_notify_run_end() { trip notify; }
            mac_ops_emergency_purge() { trip purge; }
            mac_ops_take_snapshot() { trip snapshot; }
            mac_ops_run_modules() { trip modules; }
            [[ "$(whence -w launchctl)" == "launchctl: function" ]] || { print REAL_LAUNCHCTL; exit 9; }
            _mac_ops_cmd_run ""
        ' _ "${MAC_OPS_ROOT}" >"${fx}/out" 2>"${fx}/err"
        rc=$?
        out=$(cat "${fx}/out"); err=$(cat "${fx}/err")
        assert_output_not_contains "${out}${err}" "TRIPWIRE" "${mode}: nothing after the lock step runs"
        assert_output_not_contains "${out}${err}" "REAL_LAUNCHCTL" "${mode}: launchctl is a test function"
        assert_eq "$(cat "${lock}")" "${before}" "${mode}: the holder's lock file is untouched"
        assert_eq "$(print -r -- "${fx}"/ops/runs/*.json(N) | wc -w | tr -d ' ')" "0" "${mode}: no run manifest written"
        case "${mode}" in
            interactive-dry)
                assert_eq "${rc}" "1" "interactive --dry-run with the lock held exits non-zero"
                assert_output_contains "${err}" "Nothing was previewed: run PID $$ holds the run lock (started 10m ago)" "interactive --dry-run says on stderr that nothing was previewed, with holder PID and age"
                ;;
            *)
                assert_eq "${rc}" "0" "${mode}: lock held still exits 0"
                assert_output_not_contains "${out}${err}" "Nothing was previewed" "${mode}: no 'nothing was previewed' line"
                ;;
        esac
    done
    rm -rf -- "${fx}"
}
test_dry_run_lock_held

# --- Teardown ---
rm -rf -- "${TEST_TMPDIR}"

# --- Result summary ---
print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="

if [[ ${TESTS_FAILED} -gt 0 ]]; then
    exit 1
fi
exit 0

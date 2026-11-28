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

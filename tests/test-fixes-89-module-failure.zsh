#!/bin/zsh
# =============================================================================
# mac-ops: #89 a module that returns non-zero is warned about
# A file module failing inside its parallel subshell (and a process module,
# and --module) logs one WARN naming the module and its exit status; it is
# counted with the run's warnings. mac_ops_run_modules still returns 0.
# Everything runs in a mktemp -d fixture (HOME and every MAC_OPS_* root);
# the module functions are stand-ins, nothing is moved or signalled.
# =============================================================================
setopt NO_ERR_EXIT NO_PIPE_FAIL

# --- Isolation: drop inherited settings, point everything into a fixture ---
for _v in ${(k)parameters[(I)MAC_OPS_*]} ${(k)parameters[(I)_MAC_OPS_*]}; do unset "${_v}"; done
unset _v
MAC_OPS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_TMPDIR=$(mktemp -d)
TEST_TMPDIR="${TEST_TMPDIR:A}"
if [[ -z "${TEST_TMPDIR}" || ! -d "${TEST_TMPDIR}" ]]; then
    print "[ABORT] cannot create fixture directory"
    exit 1
fi
export HOME="${TEST_TMPDIR}/home"
export MAC_OPS_HOME="${TEST_TMPDIR}/mac-ops-home"
export MAC_OPS_TRASH_DIR="${MAC_OPS_HOME}/.trash"
export MAC_OPS_META_DIR="${MAC_OPS_HOME}/.metadata"
export MAC_OPS_LOG_DIR="${MAC_OPS_HOME}/.logs"
export MAC_OPS_LOCK_FILE="${MAC_OPS_HOME}/mac-ops.lock"
export MAC_OPS_CONFIG_FILE="${MAC_OPS_HOME}/config.plist"
export MAC_OPS_TMP_DIR="${TEST_TMPDIR}/tmp-root"
export MAC_OPS_VAR_FOLDERS_DIR="${TEST_TMPDIR}/vf"
export MAC_OPS_DRY_RUN=false
export MAC_OPS_VERBOSE=true
export MAC_OPS_FORCE=false
export MAC_OPS_SCHEDULED=false
export MAC_OPS_TRASH_RETENTION_HOURS=72

_iso_user=$(id -un 2>/dev/null)
_iso_real_home=""
if [[ "${_iso_user}" =~ '^[A-Za-z0-9._-]+$' ]]; then
    eval "_iso_real_home=~${_iso_user}"
fi
if [[ -z "${_iso_real_home}" || "${_iso_real_home}" != /* ]]; then
    print "[ABORT] cannot determine the real home directory of '${_iso_user}'"
    exit 1
fi
if [[ "${HOME}" == "${_iso_real_home}" || "${HOME:A}" == "${_iso_real_home:A}" ]]; then
    print "[ABORT] HOME is the real home directory (${HOME})"
    exit 1
fi
for _iso_var in HOME MAC_OPS_HOME MAC_OPS_TRASH_DIR MAC_OPS_META_DIR MAC_OPS_LOG_DIR \
    MAC_OPS_LOCK_FILE MAC_OPS_CONFIG_FILE MAC_OPS_TMP_DIR MAC_OPS_VAR_FOLDERS_DIR; do
    if [[ "${(P)_iso_var}" != "${TEST_TMPDIR}/"?* || "${(P)_iso_var}" == *"/../"* ]]; then
        print "[ABORT] ${_iso_var} is not inside the fixture directory: ${(P)_iso_var}"
        exit 1
    fi
done
unset _iso_user _iso_real_home _iso_var
mkdir -p "${HOME}" "${MAC_OPS_TMP_DIR}" "${MAC_OPS_VAR_FOLDERS_DIR}"
CHAR_GUARD_OK=1

source "${MAC_OPS_ROOT}/tests/test-characterization-helpers.zsh"
for _lib in core/config core/logger utils/format; do
    source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1
done
char_after_source
char_install_stubs


print "=== mac-ops #89 failed module warning tests ==="
print ""

# =============================================================================
# A file module that returns non-zero inside its parallel subshell logs one
# WARN (name, exit status), counted in the run's event file like every other
# WARN; the run's return value stays 0. A child zsh under ERR_EXIT as
# bin/mac-ops; the modules are stand-ins (no module code runs).
# =============================================================================
print "[TEST] failed_file_module_is_warned_and_counted"
F1="${TEST_TMPDIR}/f1"; mkdir -p "${F1}/stats"
out=$(zsh -f -c '
    setopt ERR_EXIT PIPE_FAIL
    [[ "${HOME}" == "$2"/* ]] || exit 9
    # Read by the configuration loader when it is sourced
    export MAC_OPS_MODULE_ZOMBIE_KILLER_ENABLED=true
    for f in core/config core/logger core/dispatch utils/format utils/parallel; do
        source "$1/lib/${f}.zsh"
    done
    mac_ops_load_config
    MAC_OPS_FILE_MODULES=(cache tmp log)
    MAC_OPS_PROCESS_MODULES=(zombie)
    mac_ops_cache_cleanup() { return 3; }
    mac_ops_tmp_cleanup() { return 0; }
    mac_ops_log_cleanup() { MAC_OPS_CLEANED_COUNT=4; return 1; }
    mac_ops_zombie_killer() { return 2; }
    mac_ops_log_events_begin "${MAC_OPS_LOG_DIR}/.events.f1"
    rc=0
    mac_ops_run_modules "" "$3/stats" || rc=$?
    print -r -- "RUN_MODULES_RC=${rc} CLEANED=${MAC_OPS_CLEANED_COUNT}"
    mac_ops_log_events_count WARN && print -r -- "WARN_COUNT=${REPLY}"
    mac_ops_log_events_count ERROR && print -r -- "ERROR_COUNT=${REPLY}"
    mac_ops_log_events_end
    print -r -- "SURVIVED"
' _ "${MAC_OPS_ROOT}" "${TEST_TMPDIR}" "${F1}" 2>&1)
assert_contains "${out}" "SURVIVED" "the run goes on under ERR_EXIT"
assert_contains "${out}" "RUN_MODULES_RC=0 CLEANED=4" "mac_ops_run_modules still returns 0; a failed module's counters are kept"
assert_contains "${out}" "[WARN] Module cache-cleanup failed (exit status 3); the run continues with the other modules" "WARN names the file module and its exit status"
assert_contains "${out}" "[WARN] Module log-cleanup failed (exit status 1)" "WARN for a second failing file module"
assert_contains "${out}" "[WARN] Module zombie-killer failed (exit status 2)" "WARN for a failing process module"
assert_not_contains "${out}" "Module tmp-cleanup failed" "no WARN for a module that returned 0"
assert_not_contains "${out}" "Some modules timed out or failed" "the failure is not reported again as timed out or failed"
assert_contains "${out}" "WARN_COUNT=3" "the three WARNs are counted for the manifest and notification (parallel subshells included)"
assert_contains "${out}" "ERROR_COUNT=0" "no ERROR: a failed module does not make the run failed"
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]

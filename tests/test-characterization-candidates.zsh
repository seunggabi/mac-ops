#!/bin/zsh
# =============================================================================
# mac-ops characterization (#61): candidate sets and refusal reasons of the
# six file modules (browser, cache, dev/Xcode, log, orphan-app, tmp)
#
# For each module one fixture tree holds an item of every protection type the
# module can meet. mac_ops_trash_move is replaced by a recorder, so the test
# pins (a) the exact set of paths a module hands to the trash and (b) the
# first log line that names each refused item. This records what the code
# does today, right or wrong; lines marked
#   # characterization: current behaviour, see #60
# pin behaviour that looks like a defect and is not a requirement.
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
export MAC_OPS_DRY_RUN=true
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
for _lib in core/config core/logger core/lock core/trash core/safety core/ignore core/disk \
    utils/format utils/security-keywords utils/running \
    modules/tmp-cleanup modules/log-cleanup modules/cache-cleanup modules/browser-cleanup \
    modules/dev-cleanup modules/orphan-app-cleanup; do
    source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1
done
char_after_source
char_install_stubs

# Size guard limit for every case: 64 KiB (oversized fixtures are 200 KiB)
MAC_OPS_MAX_SINGLE_FILE_BYTES=65536

# User ignore rules shared by every module (the case runner loads them)
cat > "${MAC_OPS_HOME}/ignore" <<EOF
[path]
${HOME}/Library/Logs/App/cx_ign.log
${HOME}/Library/Caches/cx_ign
${HOME}/Library/Caches/Google/Chrome/Default/Cache/cx_ign
${HOME}/Library/Developer/Xcode/DerivedData/cx_ign
${HOME}/Library/Developer/CoreSimulator/Caches/cx_simign
${HOME}/Library/Caches/com.cxv.ignpath
${MAC_OPS_TMP_DIR}/cx_ign.tmp
[bundle]
com.cxv.ignbundle
EOF

print "=== mac-ops characterization: candidate sets and refusal reasons ==="
print ""

# =============================================================================
# log-cleanup
# =============================================================================
LOGS="${HOME}/Library/Logs"
DIAG="${LOGS}/DiagnosticReports"

build_log_fixture() {
    char_discard "${LOGS}"
    make_file "${LOGS}/App/cx_plain.log"                  # old: moved
    make_file "${LOGS}/App/cx_toonew.log"                 # fresh: not a candidate
    make_file "${LOGS}/App/cx_note.txt"                   # old, not a log extension
    make_file "${LOGS}/Fortinet/cx_sec.log"               # security software keyword
    make_file "${LOGS}/App/cx_ign.log"                    # user ignore rule
    make_file "${LOGS}/App/cx_open.log"                   # held open
    make_file "${LOGS}/App/cx_big.log" 200                # over the size guard
    make_file "${LOGS}/App/cx_wl.log"                     # whitelisted path
    make_file "${LOGS}/com.example.running/cx_runapp.log" # owned by a running app
    make_file "${LOGS}/a/b/c/d/e/cx_deep.log"             # depth 6, beyond -maxdepth 5
    make_file "${DIAG}/cx_diagold.crash"                  # old diagnostic report
    make_file "${DIAG}/cx_diagmid.crash"                  # 15 days: inside the 30-day floor
    make_old "${LOGS}"
    touch "${LOGS}/App/cx_toonew.log"
    make_age "${DIAG}/cx_diagmid.crash" 15
}

case_log() {
    char_record_trash
    CHAR_LSOF_OPEN="${LOGS}/App/cx_open.log"
    CHAR_BUNDLES="com.example.running"
    MAC_OPS_WHITELIST+=("${LOGS}/App/cx_wl.log")
    mac_ops_log_cleanup
}

print "[TEST] log_candidates"
for mode in true false; do
    build_log_fixture
    MAC_OPS_DRY_RUN=${mode} char_case case_log
    assert_no_unexpected "log (dry-run=${mode})"
    assert_set "${CASE_MOVES}" "${LOGS}/App/cx_plain.log|log-expired|log-cleanup
${LOGS}/com.example.running/cx_runapp.log|log-expired|log-cleanup
${DIAG}/cx_diagold.crash|diagnostic-report-expired|log-cleanup" "log (dry-run=${mode}): exact candidate set"
done
assert_first_line cx_sec.log "[DEBUG] Protected, skipped (log-cleanup): ${LOGS}/Fortinet/cx_sec.log (reason: security software path)" "log: security item, first line"
assert_first_line cx_open.log "[DEBUG] Protected, skipped (log-cleanup): ${LOGS}/App/cx_open.log (reason: open by a running process)" "log: open item, first line"
assert_first_line cx_wl.log "[WARN] Protected path: ${LOGS}/App/cx_wl.log (rule: ${LOGS}/App/cx_wl.log)" "log: whitelisted item, first line"
assert_first_line cx_big.log "[WARN] Size guard: skipped ${LOGS}/App/cx_big.log (*), larger than the MaxSingleFileBytes limit of *. Raise MaxSingleFileBytes or use --force to move it." "log: oversized item, first line"
assert_first_line cx_ign.log "[DEBUG] User ignore (path): ${LOGS}/App/cx_ign.log" "log: user-ignored item, first line"
assert_no_line cx_toonew.log "log: fresh item, no line"
assert_no_line cx_note.txt "log: non-log extension, no line"
assert_no_line cx_deep.log "log: item below depth 5, no line"
assert_no_line cx_diagmid.crash "log: 15-day diagnostic report, no line"
# characterization: current behaviour, see #60 (log-cleanup has no running-app check)
assert_contains "${CASE_MOVES}" "${LOGS}/com.example.running/cx_runapp.log|" "log: a running app's log is a candidate"

print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]

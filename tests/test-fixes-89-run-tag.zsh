#!/bin/zsh
# =============================================================================
# mac-ops: run tag in a module subshell that outlives the run (#89)
# A subshell forked during a run keeps its own copy of the run ID. Once the
# parent has ended the run (mac_ops_trash_run_end), a later move from that
# subshell must carry no run tag and must not re-create the run's move list:
# the manifest does not list it, so restore --run must not restore it.
# Everything runs in a mktemp -d fixture: HOME and every MAC_OPS_* root are
# inside it, checked before anything is sourced.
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
export MAC_OPS_VERBOSE=false
export MAC_OPS_FORCE=false
export MAC_OPS_SCHEDULED=false
export MAC_OPS_TRASH_RETENTION_HOURS=72
export MAC_OPS_TRASH_SKIP_OPEN_DIRS=false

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
assert_contains() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" == *"$2"* ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (output does not contain: '$2')"
        print -r -- "$1" | sed 's/^/        | /' | head -20
    fi
}
assert_not_contains() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" != *"$2"* ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (output contains: '$2')"
    fi
}

# --- Module loading ---
source "${MAC_OPS_ROOT}/lib/core/config.zsh"
source "${MAC_OPS_ROOT}/lib/core/logger.zsh"
source "${MAC_OPS_ROOT}/lib/core/lock.zsh"
source "${MAC_OPS_ROOT}/lib/core/trash.zsh"
source "${MAC_OPS_ROOT}/lib/core/safety.zsh"
source "${MAC_OPS_ROOT}/lib/core/disk.zsh"
source "${MAC_OPS_ROOT}/lib/utils/format.zsh"
mac_ops_init_dirs

# Never reach the real notification centre
osascript() { return 0; }
mac_ops_notify() { return 0; }

# --- Helpers ---
RUN="20261129T000000-89"
MOVES="${MAC_OPS_HOME}/.tmp/run_${RUN}.moves"
reset_trash() {
    export MAC_OPS_DRY_RUN=false
    chmod -R u+rwx "${MAC_OPS_HOME}/.tmp" 2>/dev/null
    rm -rf -- "${MAC_OPS_TRASH_DIR}" "${HOME}/w" "${MAC_OPS_HOME}/.tmp"
    mkdir -p "${MAC_OPS_TRASH_DIR}" "${HOME}/w" "${MAC_OPS_HOME}/.tmp"
    _mac_ops_index_reset
    _mac_ops_index_write
}
trash_item() {   # <name>: create ~/w/<name> and move it to the trash
    print -r -- "data $1" > "${HOME}/w/$1"
    mac_ops_trash_move "${HOME}/w/$1" "test" "mod-t" >/dev/null 2>&1
}
runid_of() {     # run tag of the record for ~/w/<name> ("none" without a record)
    local k found=none
    _mac_ops_index_read
    for k in "${_MAC_OPS_IDX_KEYS[@]}"; do
        [[ "${_MAC_OPS_IDX_ORIG[${k}]}" == "${HOME}/w/$1" ]] && found="${_MAC_OPS_IDX_RUNID[${k}]}"
    done
    print -r -- "${found}"
}
in_trash() { [[ -e "${MAC_OPS_TRASH_DIR}${HOME}/w/$1" ]] && print kept || print gone; }
moves_lists() { ls "${MAC_OPS_HOME}/.tmp" 2>/dev/null | grep -c '\.moves$'; }
# Wait (bounded) until a file exists
wait_for() {
    local i
    for (( i = 0; i < 200; i++ )); do
        [[ -e "$1" ]] && return 0
        sleep 0.05
    done
    return 1
}

# =============================================================================
# Control: a subshell move while the run is active is tagged and listed
# =============================================================================
print "[TEST] a module subshell move during the run is tagged and listed"
reset_trash
mac_ops_trash_run_begin "${RUN}"
( trash_item during.txt )
assert_eq "$(runid_of during.txt)" "${RUN}" "subshell move during the run carries the run tag"
assert_eq "$(wc -l < "${MOVES}" | tr -d ' ')" "1" "subshell move is in the run's move list"
mac_ops_trash_run_end

# =============================================================================
# A subshell forked during the run moves after the parent ended the run
# =============================================================================
print "[TEST] a subshell that outlives the run: later moves carry no run tag"
reset_trash
GATE="${TEST_TMPDIR}/gate"
DONE="${TEST_TMPDIR}/done"
rm -f -- "${GATE}" "${DONE}"
mac_ops_trash_run_begin "${RUN}"
trash_item in-run.txt
# Forked while the run is active: it holds its own copy of the run ID and
# of the move list path, as a module subshell of an aborted parent does
(
    wait_for "${GATE}" || exit 1
    trash_item orphan1.txt
    trash_item orphan2.txt
    : > "${DONE}"
) &
orphan_pid=$!
mac_ops_trash_run_end
: > "${GATE}"
wait "${orphan_pid}"
assert_eq "$([[ -e "${DONE}" ]] && print done)" "done" "the subshell made its moves"
assert_eq "$(runid_of in-run.txt)" "${RUN}" "the run's own move is tagged"
assert_eq "$(in_trash orphan1.txt)/$(in_trash orphan2.txt)" "kept/kept" "the subshell's moves are in the trash"
assert_eq "$(runid_of orphan1.txt)" "" "first move after run_end carries no run tag"
assert_eq "$(runid_of orphan2.txt)" "" "second move after run_end carries no run tag"
assert_eq "$(moves_lists)" "0" "the ended run's move list is not re-created"
rc=0; out=$(mac_ops_trash_restore_run "${RUN}" 1 2>&1) || rc=$?
assert_eq "${rc}" "0" "restore --run succeeds"
assert_contains "${out}" "RESTORED: ${HOME}/w/in-run.txt" "the run's own move is restored"
assert_not_contains "${out}" "orphan1.txt" "first later move is not restored by --run"
assert_not_contains "${out}" "orphan2.txt" "second later move is not restored by --run"
assert_contains "${out}" "1 restored, 0 refused, 0 failed, 0 no longer in the trash" "summary matches the manifest"
assert_eq "$(in_trash orphan1.txt)/$(in_trash orphan2.txt)" "kept/kept" "later moves stay in the trash (restorable by path)"
rc=0; out=$(mac_ops_trash_restore "${HOME}/w/orphan1.txt" 2>&1) || rc=$?
assert_eq "${rc}" "0" "a later move is restorable by its path"

# =============================================================================
# Fail toward untagged: a run whose move list could not be created
# =============================================================================
print "[TEST] a run without a move list tags nothing (the manifest lists nothing)"
reset_trash
chmod 555 "${MAC_OPS_HOME}/.tmp"
out=$(mac_ops_trash_run_begin "${RUN}" 2>&1; trash_item nolist.txt; print "id=${_MAC_OPS_TRASH_RUN_ID}"; mac_ops_trash_run_end)
chmod 755 "${MAC_OPS_HOME}/.tmp"
assert_contains "${out}" "Cannot create the run move list" "the missing move list is warned about"
assert_contains "${out}" "id=${RUN}" "the run itself was begun"
assert_eq "$(in_trash nolist.txt)" "kept" "the move still happens"
assert_eq "$(runid_of nolist.txt)" "" "the move carries no run tag"

# --- Teardown ---
chmod -R u+rwx "${TEST_TMPDIR}" 2>/dev/null
rm -rf -- "${TEST_TMPDIR}"

print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="
(( TESTS_FAILED == 0 ))
